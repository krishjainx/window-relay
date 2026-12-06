import AppKit
import ApplicationServices
import Carbon.HIToolbox
import SwiftUI

@MainActor
final class Switcher: NSObject, NSApplicationDelegate {
    private let name = "Window Relay"
    private let inventory = WindowInventory()
    private let previews = Previews()
    private let shortcut = Shortcut()
    private let model = PickerModel()
    private let panel = PickerPanel()
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)

    private var timer: Timer?
    private var focusObservation: Task<Void, Never>?
    private var load: Task<Void, Never>?
    private var reveal: Task<Void, Never>?
    private var activation: Task<Void, Never>?
    private var session: UUID?
    private var queuedSteps: [(Int, Int)] = []
    private var pendingCommit = false
    private var launchScreen: NSScreen?
    private var lastPermissionStatus: PermissionStatus?
    private var search: SearchModel?
    private var searchKeys: Any?
    private var chromeJob: Task<Void, Never>?
    private var chromePID: pid_t?
    private let chromeEnabledKey = "searchChromeTabs"
    private let commandTabKey = "useCommandTab"
    private let missionControlKey = "useOptionWMissionControl"

    private struct PermissionStatus: Equatable {
        let accessibility: Bool
        let capture: Bool
        let shortcut: Bool
        let commandTab: Bool
        let missionControl: Bool
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem.button?.image = NSImage(
            systemSymbolName: "rectangle.on.rectangle",
            accessibilityDescription: name
        )
        statusItem.button?.toolTip = name

        shortcut.prefersCommandTab = UserDefaults.standard.object(forKey: commandTabKey) as? Bool ?? true
        shortcut.prefersMissionControl = UserDefaults.standard.object(forKey: missionControlKey) as? Bool ?? true
        shortcut.onAction = { [weak self] action in self?.handle(action) }
        refreshPermissions()
        let polling = Timer(timeInterval: 0.4, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        RunLoop.main.add(polling, forMode: .common)
        timer = polling
    }

    func applicationWillTerminate(_ notification: Notification) {
        timer?.invalidate()
        shortcut.uninstall()
        dismiss()
    }

    private func poll() {
        refreshPermissions()
        guard AXIsProcessTrusted(), session == nil, activation == nil, focusObservation == nil,
              let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        focusObservation = Task {
            await inventory.rememberFocus(of: app.processIdentifier)
            focusObservation = nil
        }
    }

    private func refreshPermissions() {
        let trusted = AXIsProcessTrusted()
        if trusted { shortcut.install() }
        if !trusted && shortcut.isInstalled {
            shortcut.uninstall()
            dismiss()
        }
        let status = PermissionStatus(accessibility: trusted, capture: CGPreflightScreenCaptureAccess(),
                                      shortcut: shortcut.isInstalled, commandTab: shortcut.handlesCommandTab,
                                      missionControl: shortcut.prefersMissionControl)
        guard status != lastPermissionStatus else { return }
        if !status.capture {
            previews.clear()
            model.images.removeAll()
        }
        model.canCapture = status.capture
        lastPermissionStatus = status
        rebuildMenu(status)
    }

    private func rebuildMenu(_ status: PermissionStatus) {
        let menu = NSMenu()
        menu.autoenablesItems = false
        addItem("Show Window Switcher", action: #selector(showFromMenu), enabled: status.accessibility, to: menu)
        addItem("Search Windows and Chrome Tabs…", action: #selector(openSearch), enabled: status.accessibility, to: menu)
        menu.addItem(.separator())
        let commandTab = addItem("Use Command–Tab", action: #selector(toggleCommandTab),
                                 enabled: status.accessibility, to: menu)
        commandTab.state = status.commandTab ? .on : .off
        let missionControl = addItem("Use Option–W for Mission Control", action: #selector(toggleMissionControlShortcut),
                                     to: menu)
        missionControl.state = status.missionControl ? .on : .off
        menu.addItem(.separator())
        if !status.accessibility {
            addItem("Grant Accessibility…", action: #selector(requestAccessibility), to: menu)
        } else if !status.shortcut {
            addItem("Open Input Monitoring Settings…", action: #selector(openInputSettings), to: menu)
        }
        if !status.capture {
            addItem("Enable Window Previews…", action: #selector(requestCapture), to: menu)
        }
        if !status.accessibility || !status.capture || !status.shortcut { menu.addItem(.separator()) }
        addItem("Quit \(name)", action: #selector(quit), to: menu)
        statusItem.menu = menu
    }

    @discardableResult
    private func addItem(_ title: String, action: Selector, enabled: Bool = true, to menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.isEnabled = enabled
        menu.addItem(item)
        return item
    }

    @objc private func toggleCommandTab() {
        dismiss()
        let enabled = !shortcut.handlesCommandTab
        shortcut.prefersCommandTab = enabled
        UserDefaults.standard.set(enabled, forKey: commandTabKey)
        refreshPermissions()
        if enabled && !shortcut.handlesCommandTab { NSSound.beep() }
    }

    @objc private func toggleMissionControlShortcut() {
        shortcut.prefersMissionControl.toggle()
        UserDefaults.standard.set(shortcut.prefersMissionControl, forKey: missionControlKey)
        refreshPermissions()
    }

    private func showMissionControl() {
        dismiss()
        let workspace = NSWorkspace.shared
        guard let url = workspace.urlForApplication(withBundleIdentifier: "com.apple.exposelauncher") else {
            NSSound.beep()
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        workspace.openApplication(at: url, configuration: configuration)
    }

    @objc private func requestAccessibility() {
        if AXIsProcessTrusted() {
            openPrivacyPane("Privacy_Accessibility")
        } else {
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        }
    }

    @objc private func requestCapture() {
        _ = CGRequestScreenCaptureAccess()
        openPrivacyPane("Privacy_ScreenCapture")
    }

    @objc private func openInputSettings() {
        if CGPreflightListenEventAccess() {
            openPrivacyPane("Privacy_ListenEvent")
        } else {
            _ = CGRequestListenEventAccess()
        }
    }

    private func openPrivacyPane(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    @objc private func showFromMenu() {
        guard session == nil else { return }
        shortcut.openFromMenu()
        start(step: 0, modifier: nil)
    }

    private func handle(_ action: Shortcut.Action) {
        if let search {
            switch action {
            case .cycle(let step, _): search.move(step)
            case .move(_, let vertical): search.move(vertical)
            case .cancel: dismiss()
            case .outsideClick: dismissOnOutsideClick()
            case .missionControl: showMissionControl()
            case .commit, .search: break
            }
            return
        }
        switch action {
        case .cycle(let step, let modifier):
            if session == nil {
                start(step: step, modifier: modifier)
            } else if load != nil {
                queuedSteps.append((step, 0))
            } else {
                if let modifier { model.releaseModifier = modifier }
                move(step, 0)
            }
        case .move(let horizontal, let vertical):
            if load != nil {
                queuedSteps.append((horizontal, vertical))
            } else {
                move(horizontal, vertical)
            }
        case .commit:
            if load != nil {
                pendingCommit = true
            } else {
                select(model.selection)
            }
        case .cancel:
            dismiss()
        case .search:
            openSearch()
        case .outsideClick:
            dismissOnOutsideClick()
        case .missionControl:
            showMissionControl()
        }
    }

    private func dismissOnOutsideClick() {
        if panel.isVisible && !panel.frame.contains(NSEvent.mouseLocation) { dismiss() }
    }

    private func start(step: Int, modifier: Shortcut.Modifier?) {
        guard AXIsProcessTrusted() else {
            shortcut.closePicker()
            return
        }
        let token = UUID()
        session = token
        model.releaseModifier = modifier
        launchScreen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        queuedSteps.removeAll()
        pendingCommit = false
        let previousActivation = activation

        load = Task {
            await previousActivation?.value
            guard session == token else { return }
            let workspace = NSWorkspace.shared
            let frontmost = workspace.frontmostApplication?.processIdentifier
            let ownPID = ProcessInfo.processInfo.processIdentifier
            let applications = workspace.runningApplications.filter {
                $0.activationPolicy == .regular && !$0.isTerminated && $0.processIdentifier != ownPID
            }.sorted {
                ($0.processIdentifier == frontmost ? 0 : 1) < ($1.processIdentifier == frontmost ? 0 : 1)
            }
            let apps = applications.map {
                WindowApplication(pid: $0.processIdentifier, name: $0.localizedName ?? "Application")
            }
            let result = await inventory.snapshot(apps: apps, frontmost: frontmost)
            guard session == token else { return }
            load = nil
            model.windows = result.windows
            model.icons = Dictionary(uniqueKeysWithValues: applications.compactMap { application in
                application.icon.map { (application.processIdentifier, $0) }
            })
            if let search {
                search.setWindows(result.windows)
                return
            }
            model.layout = PickerLayout(count: result.windows.count,
                available: launchScreen?.visibleFrame.size ?? CGSize(width: 1200, height: 800))
            if result.windows.isEmpty {
                if pendingCommit {
                    dismiss()
                } else {
                    showPanel()
                }
                return
            }
            let current = result.windows.firstIndex { $0.id == result.current }
            if let current {
                model.selection = wrapped(current + step, count: result.windows.count)
            } else {
                model.selection = step < 0 ? result.windows.count - 1 : 0
            }
            for (horizontal, vertical) in queuedSteps {
                model.selection = nextSelection(horizontal, vertical)
            }
            if pendingCommit {
                select(model.selection)
                return
            }
            model.images.removeAll()
            loadPage()
            if modifier == nil {
                showPanel()
            } else {
                reveal = Task {
                    try? await Task.sleep(for: .milliseconds(105))
                    guard !Task.isCancelled, session == token else { return }
                    showPanel()
                }
            }
        }
    }

    private func showPanel() {
        guard let token = session else { return }
        let view = PickerView(model: model, select: { [weak self] id in
            guard let self, session == token,
                  let index = model.windows.firstIndex(where: { $0.id == id }) else { return }
            select(index)
        }, changePage: { [weak self] step in
            guard let self, session == token else { return }
            changePage(step)
        }, openSearch: { [weak self] in self?.openSearch() })
        let host = PickerHostingView(rootView: view)
        present(host, size: host.fittingSize, key: false)
    }

    private func present(_ host: NSView, size: CGSize, key: Bool) {
        guard size.width > 0, size.height > 0 else { return }
        let screenFrame = launchScreen?.visibleFrame ?? CGRect(origin: .zero, size: size)
        panel.contentView = host
        panel.setFrame(CGRect(x: screenFrame.midX - size.width / 2, y: screenFrame.midY - size.height / 2,
                              width: size.width, height: size.height).integral, display: false)
        panel.becomesKeyOnlyIfNeeded = !key
        if key {
            panel.makeKeyAndOrderFront(nil)
        } else {
            panel.orderFrontRegardless()
        }
    }

    @objc private func openSearch() {
        guard search == nil, AXIsProcessTrusted() else { return }
        if session == nil { start(step: 0, modifier: nil) }
        guard let token = session else { return }
        pendingCommit = false
        reveal?.cancel()
        reveal = nil
        previews.cancel()
        shortcut.openSearch()

        let state = SearchModel()
        if load == nil { state.setWindows(model.windows) }
        search = state
        let chrome = runningChrome()
        state.chromeStatus = chrome == nil ? .notRunning : .disabled
        let screenSize = launchScreen?.visibleFrame.size ?? CGSize(width: 1200, height: 800)
        let size = CGSize(width: min(610, screenSize.width - 36), height: min(390, screenSize.height - 36))
        let view = SearchView(model: state, picker: model, chromeIcon: chrome?.icon, size: size, select: { [weak self] id in
            guard let self, session == token else { return }
            selectSearchResult(id)
        }, chromeAction: { [weak self] in
            guard let self, session == token else { return }
            if state.chromeStatus == .permission {
                dismiss()
                openPrivacyPane("Privacy_Automation")
            } else {
                UserDefaults.standard.set(true, forKey: chromeEnabledKey)
                loadChromeTabs()
            }
        }, closeDuplicates: { [weak self] in
            guard let self, session == token else { return }
            closeReviewedDuplicates()
        }, close: { [weak self] in
            guard let self, session == token else { return }
            dismiss()
        })
        let host = PickerHostingView(rootView: view)
        present(host, size: size, key: true)
        searchKeys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let handled = MainActor.assumeIsolated { self?.handleSearchKey(event) == true }
            return handled ? nil : event
        }
        if chrome != nil, UserDefaults.standard.bool(forKey: chromeEnabledKey) { loadChromeTabs() }
    }

    private func handleSearchKey(_ event: NSEvent) -> Bool {
        guard let search, event.window === panel,
              !event.modifierFlags.contains(.command),
              !event.modifierFlags.contains(.control),
              (panel.firstResponder as? NSTextView)?.hasMarkedText() != true else { return false }
        if search.isReviewingDuplicates {
            guard event.keyCode == kVK_Escape else { return false }
            if !search.isClosingDuplicates { search.isReviewingDuplicates = false }
            return true
        }
        switch Int(event.keyCode) {
        case kVK_UpArrow: search.move(-1)
        case kVK_DownArrow: search.move(1)
        case kVK_Return, kVK_ANSI_KeypadEnter:
            if let id = search.selection { selectSearchResult(id) }
        case kVK_Escape: dismiss()
        default: return false
        }
        return true
    }

    private func runningChrome() -> NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: ChromeTabs.bundleID)
            .first { !$0.isTerminated }
    }

    private func loadChromeTabs() {
        guard let search, chromeJob == nil else { return }
        guard let pid = runningChrome()?.processIdentifier else {
            search.chromeStatus = .notRunning
            return
        }
        search.chromeStatus = .loading
        chromeJob = Task {
            defer { if self.search === search { chromeJob = nil } }
            do {
                let tabs = try await ChromeTabs.list()
                guard self.search === search else { return }
                chromePID = pid
                search.setTabs(tabs)
                search.chromeStatus = .ready
            } catch {
                guard self.search === search else { return }
                switch error {
                case ChromeError.notAuthorized: search.chromeStatus = .permission
                case ChromeError.notRunning: search.chromeStatus = .notRunning
                default: search.chromeStatus = .unavailable
                }
            }
        }
    }

    private func selectSearchResult(_ id: SearchResult.ID) {
        guard let search, !search.isOpeningTab,
              let result = search.results.first(where: { $0.id == id }) else { return }
        switch result {
        case .window(let window):
            if let index = model.windows.firstIndex(where: { $0.id == window.id }) { select(index) }
        case .tab(let tab):
            guard chromeJob == nil else { return }
            guard let chromePID, runningChrome()?.processIdentifier == chromePID else {
                search.setTabs([])
                search.message = "Chrome restarted. Reopen search to load its tabs."
                return
            }
            search.message = nil
            search.isOpeningTab = true
            chromeJob = Task {
                defer { if self.search === search { chromeJob = nil } }
                do {
                    try await ChromeTabs.activate(tab)
                    guard self.search === search else { return }
                    dismiss()
                } catch {
                    guard self.search === search else { return }
                    search.isOpeningTab = false
                    switch error {
                    case ChromeError.tabClosed: search.message = "That tab is no longer open."
                    case ChromeError.notAuthorized: search.chromeStatus = .permission
                    default: search.message = "Couldn’t switch to that Chrome tab."
                    }
                }
            }
        }
    }

    private func closeReviewedDuplicates() {
        guard let search, search.isReviewingDuplicates, chromeJob == nil else { return }
        let groups = search.selectedDuplicates
        guard !groups.isEmpty else { return }
        guard let chromePID, runningChrome()?.processIdentifier == chromePID else {
            search.isReviewingDuplicates = false
            loadChromeTabs()
            return
        }
        let plannedCount = groups.reduce(0) { $0 + $1.copies.count }
        search.message = nil
        search.isClosingDuplicates = true
        chromeJob = Task {
            defer {
                if self.search === search {
                    search.isClosingDuplicates = false
                    search.isReviewingDuplicates = false
                    chromeJob = nil
                }
            }
            do {
                let requested = try? await ChromeTabs.closeDuplicates(groups)
                try Task.checkCancellation()
                guard runningChrome()?.processIdentifier == chromePID else { throw ChromeError.notRunning }
                let tabs = try await ChromeTabs.list()
                guard self.search === search else { return }
                search.setTabs(tabs)
                guard let requested else {
                    search.message = "Chrome interrupted cleanup. The tab list has been refreshed."
                    return
                }
                let openIDs = Set(tabs.map(\.id))
                let count = requested.count - openIDs.intersection(requested).count
                let closed = count == 1 ? "Closed 1 tab" : "Closed \(count) tabs"
                let skipped = plannedCount - count
                search.message = skipped == 0 ? closed : "\(closed) · \(skipped) skipped"
            } catch {
                guard self.search === search else { return }
                search.setTabs([])
                switch error {
                case ChromeError.notAuthorized: search.chromeStatus = .permission
                case ChromeError.notRunning: search.chromeStatus = .notRunning
                default: search.chromeStatus = .unavailable
                }
            }
        }
    }

    private func nextSelection(_ horizontal: Int, _ vertical: Int) -> Int {
        let count = model.windows.count
        guard count > 0 else { return 0 }
        if vertical == 0 { return wrapped(model.selection + horizontal, count: count) }
        let columns = model.layout.columns
        let rowCount = (count + columns - 1) / columns
        let row = wrapped(model.selection / columns + vertical, count: rowCount)
        return min(row * columns + model.selection % columns, count - 1)
    }

    private func move(_ horizontal: Int, _ vertical: Int) {
        guard session != nil, !model.windows.isEmpty else { return }
        let oldPage = model.page
        model.selection = nextSelection(horizontal, vertical)
        if model.page != oldPage { loadPage() }
    }

    private func changePage(_ step: Int) {
        guard model.pageCount > 1 else { return }
        model.selection = wrapped(model.page + step, count: model.pageCount) * model.layout.capacity
        loadPage()
    }

    private func loadPage() {
        let entries = model.pageRange.map { model.windows[$0] }
        model.images = Dictionary(uniqueKeysWithValues: entries.compactMap { entry in
            previews.cached(entry).map { (entry.id, $0) }
        })
        let selected = model.windows[model.selection]
        let prioritized = [selected] + entries.filter { $0.id != selected.id }
        previews.load(prioritized) { [weak self] id, image in self?.model.images[id] = image }
    }

    private func wrapped(_ index: Int, count: Int) -> Int {
        (index % count + count) % count
    }

    private func select(_ index: Int) {
        guard session != nil, model.windows.indices.contains(index) else {
            dismiss()
            return
        }
        let window = model.windows[index]
        dismiss()
        activation = Task {
            defer { activation = nil }
            guard let app = NSRunningApplication(processIdentifier: window.pid), !app.isTerminated else { return }
            if app.isHidden { app.unhide() }
            guard await inventory.prepareToFocus(window) else { return }
            app.activate(options: [])
            await inventory.finishFocusing(window)
        }
    }

    private func dismiss() {
        session = nil
        load?.cancel()
        load = nil
        reveal?.cancel()
        reveal = nil
        chromeJob?.cancel()
        chromeJob = nil
        chromePID = nil
        search = nil
        if let searchKeys { NSEvent.removeMonitor(searchKeys) }
        searchKeys = nil
        previews.cancel()
        panel.orderOut(nil)
        panel.contentView = nil
        model.windows.removeAll()
        model.selection = 0
        model.images.removeAll()
        model.icons.removeAll()
        shortcut.closePicker()
    }
}

if CommandLine.arguments.dropFirst().first == NativeCommandTabOverride.guardArgument {
    exit(NativeCommandTabOverride.guardShortcuts())
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let switcher = Switcher()
app.delegate = switcher
app.run()
