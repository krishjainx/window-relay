import AppKit
import ApplicationServices

enum WindowID: Hashable, Sendable {
    case server(pid_t, CGWindowID)
    case accessibility(pid_t, UUID)

    var serverID: CGWindowID? {
        if case .server(_, let id) = self { return id }
        return nil
    }
}

struct WindowEntry: Identifiable, Sendable {
    let id: WindowID
    let pid: pid_t
    let title: String
    let appName: String
    let minimized: Bool
}

struct WindowApplication: Sendable {
    let pid: pid_t
    let name: String
}

actor WindowInventory {
    private struct ServerWindow {
        let id: CGWindowID
        let bounds: CGRect
        let title: String?
        let onScreen: Bool
        let order: Int
    }

    private var elements: [WindowID: AXUIElement] = [:]
    private var recency: [WindowID] = []
    private let windowNumber = AXWindowNumber()

    func rememberFocus(of pid: pid_t) {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.12)
        guard let raw = attribute(app, kAXFocusedWindowAttribute),
              CFGetTypeID(raw) == AXUIElementGetTypeID() else { return }
        let window = raw as! AXUIElement
        if let number = windowNumber.get(window) {
            remember(.server(pid, number))
        } else if let match = elements.first(where: { CFEqual($0.value, window) }) {
            remember(match.key)
        }
    }

    func snapshot(apps: [WindowApplication], frontmost: pid_t?) -> (windows: [WindowEntry], current: WindowID?) {
        let server = serverWindows()
        let oldElements = elements
        var newElements: [WindowID: AXUIElement] = [:]
        var windows: [(entry: WindowEntry, order: Int)] = []
        var current: WindowID?

        // Read the frontmost application first so a slow background app cannot change our focus anchor.
        for appInfo in apps {
            let app = AXUIElementCreateApplication(appInfo.pid)
            AXUIElementSetMessagingTimeout(app, 0.12)
            guard let appWindows = attribute(app, kAXWindowsAttribute) as? [AXUIElement] else { continue }
            let focused = appInfo.pid == frontmost ? attribute(app, kAXFocusedWindowAttribute) : nil
            var candidates = server[appInfo.pid, default: []]

            // Direct IDs take precedence over geometry matching, even when windows overlap exactly.
            let numbered = appWindows.map { ($0, windowNumber.get($0)) }
            let reserved = Set(numbered.compactMap { $0.1 })

            for (window, number) in numbered {
                let title = (attribute(window, kAXTitleAttribute) as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let minimized = attribute(window, kAXMinimizedAttribute) as? Bool ?? false
                let subrole = attribute(window, kAXSubroleAttribute) as? String

                let match: ServerWindow?
                if let number {
                    match = candidates.first { $0.id == number }
                } else {
                    match = matchWindow(window, title: title, candidates: candidates.filter { !reserved.contains($0.id) })
                }

                switch subrole {
                case kAXStandardWindowSubrole, kAXDialogSubrole:
                    break
                case nil, kAXUnknownSubrole:
                    guard match != nil else { continue }
                default:
                    continue
                }

                if let match { candidates.removeAll { $0.id == match.id } }
                let id: WindowID
                if let number = number ?? match?.id {
                    id = .server(appInfo.pid, number)
                } else {
                    id = oldElements.first { CFEqual($0.value, window) }?.key
                        ?? .accessibility(appInfo.pid, UUID())
                }
                guard newElements[id] == nil else { continue }
                newElements[id] = window
                let name = title.isEmpty ? (match?.title ?? "") : title
                windows.append((
                    WindowEntry(id: id, pid: appInfo.pid, title: name.isEmpty ? appInfo.name : name,
                                appName: appInfo.name, minimized: minimized),
                    match?.order ?? Int.max
                ))
                if let focused, CFEqual(focused, window) { current = id }
            }
        }

        elements = newElements
        recency.removeAll { newElements[$0] == nil }
        if current == nil, let frontmost,
           let visible = server[frontmost, default: []].first(where: {
               $0.onScreen && newElements[.server(frontmost, $0.id)] != nil
           }) {
            current = .server(frontmost, visible.id)
        }
        if let current { remember(current) }
        let recentRanks = Dictionary(uniqueKeysWithValues: recency.enumerated().map { ($1, $0) })
        let ordered = windows.sorted {
            let left = recentRanks[$0.entry.id] ?? Int.max
            let right = recentRanks[$1.entry.id] ?? Int.max
            return left == right ? $0.order < $1.order : left < right
        }
        return (ordered.map(\.entry), current)
    }

    func prepareToFocus(_ entry: WindowEntry) -> Bool {
        guard let window = elements[entry.id], attribute(window, kAXRoleAttribute) != nil else { return false }
        let app = AXUIElementCreateApplication(entry.pid)
        AXUIElementSetMessagingTimeout(app, 0.2)
        if attribute(window, kAXMinimizedAttribute) as? Bool == true {
            AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        }
        AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(app, kAXFocusedWindowAttribute as CFString, window)
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        return true
    }

    func finishFocusing(_ entry: WindowEntry) {
        guard let window = elements[entry.id] else { return }
        AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        let result = AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        if result == .success { remember(entry.id) }
    }

    private func remember(_ id: WindowID) {
        guard recency.first != id else { return }
        recency.removeAll { $0 == id }
        recency.insert(id, at: 0)
    }

    private func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success else {
            return nil
        }
        return result
    }

    private func serverWindows() -> [pid_t: [ServerWindow]] {
        let records = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        var result: [pid_t: [ServerWindow]] = [:]
        for (order, record) in records.enumerated() {
            guard record[kCGWindowLayer as String] as? Int == 0,
                  let pid = record[kCGWindowOwnerPID as String] as? pid_t,
                  let id = record[kCGWindowNumber as String] as? CGWindowID,
                  let rawBounds = record[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: rawBounds) else { continue }
            result[pid, default: []].append(ServerWindow(
                id: id, bounds: bounds, title: record[kCGWindowName as String] as? String,
                onScreen: record[kCGWindowIsOnscreen as String] as? Bool ?? false, order: order
            ))
        }
        return result
    }

    private func matchWindow(_ window: AXUIElement, title: String, candidates: [ServerWindow]) -> ServerWindow? {
        let named = title.isEmpty ? [] : candidates.filter { $0.title == title }
        if named.count == 1 { return named.first }
        guard let rawPosition = attribute(window, kAXPositionAttribute),
              let rawSize = attribute(window, kAXSizeAttribute),
              CFGetTypeID(rawPosition) == AXValueGetTypeID(),
              CFGetTypeID(rawSize) == AXValueGetTypeID() else { return nil }

        var position = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(rawPosition as! AXValue, .cgPoint, &position),
              AXValueGetValue(rawSize as! AXValue, .cgSize, &size) else { return nil }
        let pool = named.isEmpty ? candidates : named
        let matches = pool.filter {
            abs($0.bounds.minX - position.x) <= 2 && abs($0.bounds.minY - position.y) <= 2 &&
            abs($0.bounds.width - size.width) <= 2 && abs($0.bounds.height - size.height) <= 2
        }
        return matches.count == 1 ? matches.first : nil
    }
}

private struct AXWindowNumber {
    // macOS does not expose a public direct mapping between AX windows and WindowServer IDs.
    // Resolve the optional symbol at runtime so switching still works if macOS removes it.
    private typealias Lookup = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    private let lookup: Lookup?

    init() {
        lookup = dlsym(dlopen(nil, RTLD_LAZY), "_AXUIElementGetWindow").map {
            unsafeBitCast($0, to: Lookup.self)
        }
    }

    func get(_ window: AXUIElement) -> CGWindowID? {
        var id = kCGNullWindowID
        guard lookup?(window, &id) == .success, id != kCGNullWindowID else { return nil }
        return id
    }
}
