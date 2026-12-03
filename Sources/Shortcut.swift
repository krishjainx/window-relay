import AppKit
import Carbon.HIToolbox

@MainActor
final class Shortcut {
    enum Action {
        case cycle(Int)
        case move(Int, Int)
        case commit
        case cancel
        case search
        case outsideClick
    }

    private enum TabHold {
        case repeating(next: TimeInterval)
        case stopped
    }

    var onAction: ((Action) -> Void)?
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var hotkeyHandler: EventHandlerRef?
    private var forwardHotkey: EventHotKeyRef?
    private var reverseHotkey: EventHotKeyRef?
    private var keyTimer: Timer?
    private var tabHold: TabHold?
    private var engaged = false
    private var searching = false
    private var commitsOnOptionRelease = false
    private var suppressedKeys: Set<Int> = []

    var isInstalled: Bool { forwardHotkey != nil || tap != nil }

    func install() {
        if hotkeyHandler == nil { registerHotkeys() }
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
        if let forwardHotkey { UnregisterEventHotKey(forwardHotkey) }
        if let reverseHotkey { UnregisterEventHotKey(reverseHotkey) }
        if let hotkeyHandler { RemoveEventHandler(hotkeyHandler) }
        forwardHotkey = nil
        reverseHotkey = nil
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
        commitsOnOptionRelease = false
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
            guard result == noErr, hotkey.signature == 0x57524C59,
                  hotkey.id == 1 || hotkey.id == 2 else { return OSStatus(eventNotHandledErr) }
            let owner = Unmanaged<Shortcut>.fromOpaque(context)
            let step = hotkey.id == 1 ? 1 : -1
            let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            MainActor.assumeIsolated {
                let shortcut = owner.takeUnretainedValue()
                if pressed {
                    shortcut.beginCycle(step)
                } else if !Shortcut.isTabPressed {
                    shortcut.endTabHold()
                }
            }
            return noErr
        }, eventTypes.count, eventTypes, Unmanaged.passUnretained(self).toOpaque(), &hotkeyHandler)
        guard result == noErr else { return }
        RegisterEventHotKey(UInt32(kVK_Tab), UInt32(optionKey),
                            EventHotKeyID(signature: 0x57524C59, id: 1), target, 0, &forwardHotkey)
        RegisterEventHotKey(UInt32(kVK_Tab), UInt32(optionKey | shiftKey),
                            EventHotKeyID(signature: 0x57524C59, id: 2), target, 0, &reverseHotkey)
    }

    private func beginCycle(_ step: Int) {
        guard tabHold == nil else { return }
        tabHold = .repeating(next: ProcessInfo.processInfo.systemUptime + NSEvent.keyRepeatDelay)
        if !searching {
            engaged = true
            commitsOnOptionRelease = true
        }
        emit(.cycle(step))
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
        guard flags.contains(.option) else {
            releaseOption()
            return
        }
        guard flags.intersection([.command, .control]).isEmpty,
              case .repeating(let next) = tabHold, now >= next else { return }
        emit(.cycle(flags.contains(.shift) ? -1 : 1))
        tabHold = .repeating(next: max(next + NSEvent.keyRepeatInterval, now + 0.0125))
    }

    private func endTabHold() {
        tabHold = nil
        stopKeyTimerIfIdle()
    }

    private func stopKeyTimerIfIdle() {
        guard tabHold == nil, !commitsOnOptionRelease else { return }
        keyTimer?.invalidate()
        keyTimer = nil
    }

    private func releaseOption() {
        if tabHold != nil { tabHold = .stopped }
        guard engaged && commitsOnOptionRelease else { return }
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
            if !flags.contains(.maskAlternate) { releaseOption() }
        case .keyUp:
            if key == kVK_Tab { endTabHold() }
            return suppressedKeys.remove(key) != nil
        case .keyDown:
            if key == kVK_Tab && isRepeat && tabHold != nil {
                suppressedKeys.insert(key)
                return true
            }
            let isOptionTab = key == kVK_Tab && flags.contains(.maskAlternate) &&
                flags.intersection([.maskCommand, .maskControl]).isEmpty
            if isOptionTab {
                let reversed = flags.contains(.maskShift)
                if (reversed ? reverseHotkey : forwardHotkey) != nil { return false }
                suppressedKeys.insert(key)
                if !isRepeat { beginCycle(reversed ? -1 : 1) }
                return true
            }
            guard engaged else {
                return suppressedKeys.contains(key)
            }
            if searching { return false }
            switch key {
            case kVK_ANSI_Slash:
                guard flags.intersection([.maskCommand, .maskControl]).isEmpty else { return false }
                return suppress(key, action: .search)
            case kVK_Tab:
                return suppress(key, action: .cycle(flags.contains(.maskShift) ? -1 : 1))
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
