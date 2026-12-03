import Foundation

struct ChromeTab: Decodable, Identifiable, Sendable {
    let id: String
    let windowID: String
    let windowTitle: String
    let title: String
    let url: String

    var displayTitle: String {
        if !title.isEmpty { return title }
        return website ?? "Untitled tab"
    }

    var website: String? {
        URLComponents(string: url)?.host
    }
}

enum ChromeError: Error {
    case notRunning
    case notAuthorized
    case tabClosed
    case unavailable
}

enum ChromeTabs {
    static let bundleID = "com.google.Chrome"

    static func list() async throws -> [ChromeTab] {
        let data = try await run("list")
        let reply = try JSONDecoder().decode(Reply.self, from: data)
        try reply.check()
        return reply.tabs ?? []
    }

    static func activate(_ tab: ChromeTab) async throws {
        let data = try await run("activate", tab.id, tab.windowID)
        try JSONDecoder().decode(Reply.self, from: data).check()
    }

    private struct Reply: Decodable {
        let status: String
        let tabs: [ChromeTab]?

        func check() throws {
            switch status {
            case "ok": return
            case "notRunning": throw ChromeError.notRunning
            case "denied": throw ChromeError.notAuthorized
            case "closed": throw ChromeError.tabClosed
            default: throw ChromeError.unavailable
            }
        }
    }

    private static let queue = DispatchQueue(label: "local.windowrelay.chrome", qos: .userInitiated)

    private static func run(_ arguments: String...) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    let process = Process()
                    let output = Pipe()
                    process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                    process.arguments = ["-l", "JavaScript", "-e", script] + arguments
                    process.standardOutput = output
                    process.standardError = FileHandle.nullDevice
                    try process.run()
                    let data = output.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()
                    guard process.terminationStatus == 0, !data.isEmpty else { throw ChromeError.unavailable }
                    continuation.resume(returning: data)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    // Chrome exposes window and tab IDs through its scripting dictionary. The script
    // reads metadata and selects existing tabs; it never executes code in a web page.
    private static let script = #"""
    function run(args) {
        const chrome = Application("com.google.Chrome");
        try {
            if (!chrome.running()) return JSON.stringify({status: "notRunning"});
            const windows = chrome.windows();
            if (args[0] === "list") {
                const results = [];
                for (const window of windows) {
                    try {
                        const windowID = String(window.id());
                        const windowTitle = String(window.name() || "");
                        for (const tab of window.tabs()) {
                            try {
                                results.push({
                                    id: String(tab.id()), windowID, windowTitle,
                                    title: String(tab.title() || ""), url: String(tab.url() || "")
                                });
                            } catch (error) {
                                if (error.errorNumber !== -1728 && error.errorNumber !== -1719) throw error;
                            }
                        }
                    } catch (error) {
                        if (error.errorNumber !== -1728 && error.errorNumber !== -1719) throw error;
                    }
                }
                return JSON.stringify({status: "ok", tabs: results});
            }

            const ordered = windows.map(window => ({window, id: String(window.id())}));
            const original = ordered.findIndex(entry => entry.id === args[2]);
            if (original > 0) ordered.unshift(ordered.splice(original, 1)[0]);
            for (const entry of ordered) {
                const window = entry.window;
                const tabs = window.tabs();
                const index = tabs.findIndex(tab => String(tab.id()) === args[1]);
                if (index === -1) continue;
                if (window.minimized()) window.minimized = false;
                window.activeTabIndex = index + 1;
                window.index = 1;
                chrome.activate();
                return JSON.stringify({status: "ok"});
            }
            return JSON.stringify({status: "closed"});
        } catch (error) {
            if (error.errorNumber === -1743 || error.errorNumber === -10004) {
                return JSON.stringify({status: "denied"});
            }
            if (error.errorNumber === -600) return JSON.stringify({status: "notRunning"});
            if (error.errorNumber === -1728 || error.errorNumber === -1719) return JSON.stringify({status: "closed"});
            return JSON.stringify({status: "unavailable"});
        }
    }
    """#
}
