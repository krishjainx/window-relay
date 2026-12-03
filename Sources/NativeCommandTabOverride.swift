import Foundation
import CoreGraphics

@MainActor
final class NativeCommandTabOverride {
    static let guardArgument = "--guard-command-tab"

    private let process: Process
    private let lifetime: FileHandle

    private init(process: Process, lifetime: FileHandle) {
        self.process = process
        self.lifetime = lifetime
    }

    var isRunning: Bool { process.isRunning }

    static func start() -> NativeCommandTabOverride? {
        guard let executable = Bundle.main.executableURL else { return nil }
        let process = Process()
        let lifetime = Pipe()
        let ready = Pipe()
        process.executableURL = executable
        process.arguments = [guardArgument]
        process.standardInput = lifetime
        process.standardOutput = ready
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            guard try ready.fileHandleForReading.read(upToCount: 1) == Data([1]) else {
                try? lifetime.fileHandleForWriting.close()
                process.waitUntilExit()
                return nil
            }
            return NativeCommandTabOverride(process: process, lifetime: lifetime.fileHandleForWriting)
        } catch {
            try? lifetime.fileHandleForWriting.close()
            return nil
        }
    }

    func stop() {
        try? lifetime.close()
        process.waitUntilExit()
    }

    /// This process restores the two WindowServer shortcuts when the app's pipe closes,
    /// including when the main app is force-quit or crashes.
    static func guardShortcuts() -> Int32 {
        _ = setpgid(0, 0)
        signal(SIGPIPE, SIG_IGN)
        let handle = dlopen(nil, RTLD_LAZY)
        typealias GetEnabled = @convention(c) (Int32) -> Bool
        typealias SetEnabled = @convention(c) (Int32, Bool) -> CGError
        guard let getSymbol = dlsym(handle, "CGSIsSymbolicHotKeyEnabled"),
              let setSymbol = dlsym(handle, "CGSSetSymbolicHotKeyEnabled") else { return 1 }
        let getEnabled = unsafeBitCast(getSymbol, to: GetEnabled.self)
        let setEnabled = unsafeBitCast(setSymbol, to: SetEnabled.self)
        // WindowServer symbolic IDs for Command–Tab and Command–Shift–Tab.
        let shortcuts: [Int32] = [1, 2]
        var changed: [Int32] = []
        defer { for id in changed { _ = setEnabled(id, true) } }
        for id in shortcuts {
            let wasEnabled = getEnabled(id)
            guard setEnabled(id, false) == .success else { return 1 }
            if wasEnabled { changed.append(id) }
        }
        guard shortcuts.allSatisfy({ !getEnabled($0) }) else { return 1 }
        do {
            try FileHandle.standardOutput.write(contentsOf: Data([1]))
            _ = try FileHandle.standardInput.readToEnd()
            return 0
        } catch {
            return 1
        }
    }
}
