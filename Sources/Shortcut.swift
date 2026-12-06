import AppKit
import Carbon.HIToolbox

@MainActor
final class Shortcut {
    enum Action {
        case cycle(Int, Modifier?)
        case move(Int, Int)
        case commit
        case cancel
        case search
        case outsideClick
        case missionControl
    }

    enum Modifier: UInt32 {
        case option = 1
        case command = 3

        var symbol: String { self == .option ? "⌥" : "⌘" }
        var cocoaFlag: NSEvent.ModifierFlags { self == .option ? .option : .command }
        var eventFlag: CGEventFlags { self == .option ? .maskAlternate : .maskCommand }
        var carbonFlag: Int { self == .option ? optionKey : cmdKey }

        func hotkeyID(reverse: Bool) -> UInt32 { rawValue + (reverse ? 1 : 0) }
    }

    private enum TabHold {
        case repeating(next: TimeInterval)
        case stopped
    }

    var onAction: ((Action) -> Void)?
    var prefersMissionControl = true
    var prefersCommandTab = true {
        didSet {
            attemptedCommandTab = false
            if !prefersCommandTab { stopCommandTab() }
        }
    }
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var hotkeyHandler: EventHandlerRef?
    private var hotkeys: [UInt32: EventHotKeyRef] = [:]
    private var nativeOverride: NativeCommandTabOverride?
    private var attemptedCommandTab = false
    private var keyTimer: Timer?
    private var tabHold: TabHold?
    private var engaged = false
    private var searching = false
    private var heldModifier: Modifier?
    private var suppressedKeys: Set<Int> = []

    var isInstalled: Bool { !hotkeys.isEmpty || tap != nil }
    var handlesCommandTab: Bool { nativeOverride?.isRunning == true }

    func install() {
        if hotkeyHandler == nil { registerHotkeys() }
        installEventTap()
        if prefersCommandTab, !attemptedCommandTab, isInstalled { startCommandTab() }
        if let nativeOverride, !nativeOverride.isRunning { stopCommandTab() }
    }

    private func installEventTap() {
        guard tap == nil else { return }
        let types: [CGEventType] = [.keyDown, .keyUp, .flagsChanged, .leftMouseDown, .rightMouseDown]
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask, callback: { _, type, event, context in
                guard let context else { return Unmanaged.passUnretained(event) }
                // The tap's run-loop source is installed exclusively on the main run loop.
                let owner = Unmanaged<Shortcut>.fromOpaque(context)
                let key = Int(event.getIntegerValueField(.keyboardEventKeycode))
                let flags = event.flags
                let isRepeat = type == .keyDown && event.getIntegerValueField(.keyboardEventAutorepeat) != 0
                let swallowed = MainActor.assumeIsolated {
                    owner.takeUnretainedValue().handle(type, key: key, flags: flags, isRepeat: isRepeat)
                }
                return swallowed ? nil : Unmanaged.passUnretained(event)
            }, userInfo: Unmanaged.passUnretained(self).toOpaque()
        ), let loopSource = CFMachPortCreateRunLoopSource(nil, port, 0) else { return }
        tap = port
        source = loopSource
        CFRunLoopAddSource(CFRunLoopGetMain(), loopSource, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
    }

    func uninstall() {
        closePicker()
        endTabHold()
        suppressedKeys.removeAll()
        stopCommandTab()
        attemptedCommandTab = false
        for reference in hotkeys.values { UnregisterEventHotKey(reference) }
        hotkeys.removeAll()
        if let hotkeyHandler { RemoveEventHandler(hotkeyHandler) }
        hotkeyHandler = nil
        if let tap { CFMachPortInvalidate(tap) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil
        source = nil
    }

    func openFromMenu() {
        closePicker()
        engaged = true
    }

    func openSearch() {
        closePicker()
        engaged = true
        searching = true
    }

    func closePicker() {
        engaged = false
        searching = false
        heldModifier = nil
        if tabHold != nil { tabHold = .stopped }
        stopKeyTimerIfIdle()
    }

    private func registerHotkeys() {
        let target = GetApplicationEventTarget()
        let eventTypes = [kEventHotKeyPressed, kEventHotKeyReleased].map {
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
        }
        let result = InstallEventHandler(target, { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var hotkey = EventHotKeyID()
            let result = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &hotkey)
            guard result == noErr, hotkey.signature == 0x57524C59, (1...4).contains(hotkey.id)
            else { return OSStatus(eventNotHandledErr) }
            let modifier: Modifier = hotkey.id < 3 ? .option : .command
            let owner = Unmanaged<Shortcut>.fromOpaque(context)
            let step = hotkey.id.isMultiple(of: 2) ? -1 : 1
            let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            MainActor.assumeIsolated {
                let shortcut = owner.takeUnretainedValue()
                if pressed {
                    shortcut.beginCycle(step, modifier: modifier)
                } else if !Shortcut.isTabPressed {
                    shortcut.endTabHold()
                }
            }
            return noErr
        }, eventTypes.count, eventTypes, Unmanaged.passUnretained(self).toOpaque(), &hotkeyHandler)
        guard result == noErr else { return }
        registerHotkeys(for: .option)
    }

    private func registerHotkeys(for modifier: Modifier) {
        guard hotkeyHandler != nil else { return }
        for reverse in [false, true] {
            let id = modifier.hotkeyID(reverse: reverse)
            let flags = modifier.carbonFlag | (reverse ? shiftKey : 0)
            var reference: EventHotKeyRef?
            if RegisterEventHotKey(UInt32(kVK_Tab), UInt32(flags), EventHotKeyID(signature: 0x57524C59, id: id),
                                   GetApplicationEventTarget(), 0, &reference) == noErr {
                hotkeys[id] = reference
            }
        }
    }

    private func startCommandTab() {
        attemptedCommandTab = true
        guard let override = NativeCommandTabOverride.start() else { return }
        nativeOverride = override
        registerHotkeys(for: .command)
        if [false, true].contains(where: { hotkeys[Modifier.command.hotkeyID(reverse: $0)] == nil }) {
            stopCommandTab()
        }
    }

    private func stopCommandTab() {
        for reverse in [false, true] {
            if let reference = hotkeys.removeValue(forKey: Modifier.command.hotkeyID(reverse: reverse)) {
                UnregisterEventHotKey(reference)
            }
        }
        nativeOverride?.stop()
        nativeOverride = nil
    }

    private func beginCycle(_ step: Int, modifier: Modifier) {
        guard tabHold == nil else { return }
        tabHold = .repeating(next: ProcessInfo.processInfo.systemUptime + NSEvent.keyRepeatDelay)
        engaged = true
        heldModifier = modifier
        emit(.cycle(step, modifier))
        guard keyTimer == nil else { return }
        let timer = Timer(timeInterval: 0.0125, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.pollKeys(flags: NSEvent.modifierFlags, tabPressed: self.tabHold != nil && Self.isTabPressed,
                              now: ProcessInfo.processInfo.systemUptime)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        keyTimer = timer
    }

    private static var isTabPressed: Bool {
        CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(kVK_Tab))
    }

    private func pollKeys(flags: NSEvent.ModifierFlags, tabPressed: Bool, now: TimeInterval) {
        if !tabPressed { endTabHold() }
        guard let heldModifier else { return }
        guard flags.contains(heldModifier.cocoaFlag) else {
            releaseModifier()
            return
        }
        guard flags.intersection([.command, .option, .control]) == heldModifier.cocoaFlag,
              case .repeating(let next) = tabHold, now >= next else { return }
        emit(.cycle(flags.contains(.shift) ? -1 : 1, heldModifier))
        tabHold = .repeating(next: max(next + NSEvent.keyRepeatInterval, now + 0.0125))
    }

    private func endTabHold() {
        tabHold = nil
        stopKeyTimerIfIdle()
    }

    private func stopKeyTimerIfIdle() {
        guard tabHold == nil, heldModifier == nil else { return }
        keyTimer?.invalidate()
        keyTimer = nil
    }

    private func releaseModifier() {
        guard heldModifier != nil else { return }
        heldModifier = nil
        if tabHold != nil { tabHold = .stopped }
        if searching {
            stopKeyTimerIfIdle()
            return
        }
        closePicker()
        emit(.commit)
    }

    private func handle(_ type: CGEventType, key: Int, flags: CGEventFlags, isRepeat: Bool) -> Bool {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            closePicker()
            suppressedKeys.removeAll()
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            emit(.cancel)
        case .leftMouseDown, .rightMouseDown:
            if engaged { emit(.outsideClick) }
        case .flagsChanged:
            if let heldModifier, !flags.contains(heldModifier.eventFlag) { releaseModifier() }
        case .keyUp:
            if key == kVK_Tab { endTabHold() }
            return suppressedKeys.remove(key) != nil
        case .keyDown:
            if key == kVK_ANSI_W {
                if suppressedKeys.contains(key) { return true }
                let modifiers = flags.intersection([.maskAlternate, .maskCommand, .maskControl, .maskShift, .maskSecondaryFn])
                if prefersMissionControl, !isRepeat, modifiers == .maskAlternate {
                    return suppress(key, action: .missionControl)
                }
            }
            if key == kVK_Tab && isRepeat && tabHold != nil {
                suppressedKeys.insert(key)
                return true
            }
            if key == kVK_Tab, let modifier = switchModifier(flags) {
                let reversed = flags.contains(.maskShift)
                if hotkeys[modifier.hotkeyID(reverse: reversed)] != nil { return false }
                suppressedKeys.insert(key)
                if !isRepeat { beginCycle(reversed ? -1 : 1, modifier: modifier) }
                return true
            }
            guard engaged else {
                return suppressedKeys.contains(key)
            }
            if searching { return false }
            let shortcutFlags = flags.intersection([.maskCommand, .maskAlternate, .maskControl])
            guard shortcutFlags.isEmpty || shortcutFlags == heldModifier?.eventFlag else { return false }
            switch key {
            case kVK_ANSI_Slash:
                return suppress(key, action: .search)
            case kVK_Tab:
                return suppress(key, action: .cycle(flags.contains(.maskShift) ? -1 : 1, nil))
            case kVK_LeftArrow:
                return suppress(key, action: .move(-1, 0))
            case kVK_RightArrow:
                return suppress(key, action: .move(1, 0))
            case kVK_UpArrow:
                return suppress(key, action: .move(0, -1))
            case kVK_DownArrow:
                return suppress(key, action: .move(0, 1))
            case kVK_Return, kVK_ANSI_KeypadEnter:
                closePicker()
                return suppress(key, action: .commit)
            case kVK_Escape:
                closePicker()
                return suppress(key, action: .cancel)
            default:
                break
            }
        default:
            break
        }
        return false
    }

    private func switchModifier(_ flags: CGEventFlags) -> Modifier? {
        switch flags.intersection([.maskCommand, .maskAlternate, .maskControl]) {
        case .maskAlternate: .option
        case .maskCommand: handlesCommandTab ? .command : nil
        default: nil
        }
    }

    private func suppress(_ key: Int, action: Action) -> Bool {
        suppressedKeys.insert(key)
        emit(action)
        return true
    }

    private func emit(_ action: Action) {
        // Keep app work outside the WindowServer's time-sensitive event tap callback.
        DispatchQueue.main.async { [weak self] in self?.onAction?(action) }
    }
}
