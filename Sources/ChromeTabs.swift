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
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { continuation in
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
    function disappeared(error) {
        return error.errorNumber === -1728 || error.errorNumber === -1719;
    }

    function canRetryRead(error) {
        // Some Chrome versions reject aggregate property requests.
        return disappeared(error) || error.errorNumber === -1708 || error.errorNumber === -1700 ||
            error instanceof TypeError;
    }

    function completeIDs(ids, count) {
        if (!Array.isArray(ids) || ids.length !== count) return false;
        const keys = ids.map(id => id == null ? "" : String(id));
        return keys.every(id => id !== "") && new Set(keys).size === count;
    }

    function optionalText(read) {
        try {
            return String(read() || "");
        } catch (error) {
            if (!disappeared(error)) throw error;
            return "";
        }
    }

    function readTabs(window) {
        const collection = window.tabs;
        const tabs = collection();
        if (tabs.length === 0) return [];

        // Bulk metadata can omit tabs that still appear in Chrome's tab collection.
        try {
            const records = collection.properties();
            if (Array.isArray(records) && completeIDs(records.map(record => record && record.id), tabs.length) &&
                records.every(record => "title" in record && ("url" in record || "URL" in record))) {
                return records.map(record => ({
                    id: String(record.id), title: String(record.title || ""), url: String(record.url || record.URL || "")
                }));
            }
        } catch (error) {
            if (!canRetryRead(error)) throw error;
        }

        try {
            const ids = collection.id();
            const titles = collection.title();
            const urls = collection.url();
            const currentIDs = collection.id();
            // A tab can move or close between bulk property reads.
            if (completeIDs(ids, tabs.length) && [titles, urls, currentIDs].every(Array.isArray) &&
                ids.length === titles.length && ids.length === urls.length &&
                ids.length === currentIDs.length && ids.every((id, index) => id === currentIDs[index])) {
                return ids.map((id, index) => ({
                    id: String(id), title: String(titles[index] || ""), url: String(urls[index] || "")
                }));
            }
        } catch (error) {
            if (!canRetryRead(error)) throw error;
        }

        const results = [];
        for (const tab of tabs) {
            try {
                const id = String(tab.id());
                const title = optionalText(() => tab.title());
                const url = optionalText(() => tab.url());
                results.push({id, title, url});
            } catch (error) {
                if (!disappeared(error)) throw error;
            }
        }
        return results;
    }

    function readTabIDs(window) {
        const collection = window.tabs;
        const tabs = collection();
        try {
            const ids = collection.id();
            if (completeIDs(ids, tabs.length)) return ids.map(String);
        } catch (error) {
            if (!canRetryRead(error)) throw error;
        }
        return tabs.map(tab => String(tab.id()));
    }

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
                        const windowTitle = optionalText(() => window.name());
                        for (const tab of readTabs(window)) {
                            results.push({id: tab.id, windowID, windowTitle, title: tab.title, url: tab.url});
                        }
                    } catch (error) {
                        if (!disappeared(error)) throw error;
                    }
                }
                return JSON.stringify({status: "ok", tabs: results});
            }

            const ordered = windows.map(window => ({window, id: String(window.id())}));
            const original = ordered.findIndex(entry => entry.id === args[2]);
            if (original > 0) ordered.unshift(ordered.splice(original, 1)[0]);
            for (const entry of ordered) {
                const window = entry.window;
                const index = readTabIDs(window).indexOf(args[1]);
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
            if (disappeared(error)) return JSON.stringify({status: "closed"});
            return JSON.stringify({status: "unavailable"});
        }
    }
    """#
}
