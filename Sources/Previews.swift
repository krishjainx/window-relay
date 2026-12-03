import AppKit
import ScreenCaptureKit

@MainActor
final class Previews {
    private let cache = NSCache<NSNumber, CGImage>()
    private var task: Task<Void, Never>?

    init() {
        cache.totalCostLimit = 64 * 1024 * 1024
        cache.countLimit = 80
    }

    func cached(_ entry: WindowEntry) -> CGImage? {
        guard let id = entry.id.serverID else { return nil }
        return cache.object(forKey: cacheKey(pid: entry.pid, id: id))
    }

    func cancel() {
        task?.cancel()
        task = nil
    }

    func clear() {
        cancel()
        cache.removeAllObjects()
    }

    func load(_ entries: [WindowEntry], update: @escaping (WindowID, CGImage) -> Void) {
        cancel()
        guard CGPreflightScreenCaptureAccess() else { return }
        task = Task {
            guard let content = try? await SCShareableContent.excludingDesktopWindows(
                true, onScreenWindowsOnly: false
            ), !Task.isCancelled else { return }
            let windows = Dictionary(content.windows.map { ($0.windowID, $0) }, uniquingKeysWith: { first, _ in first })
            var remaining = entries[...]
            let (results, continuation) = AsyncStream.makeStream(of: (WindowID, CGImage?).self)
            defer { continuation.finish() }

            func enqueue() -> Bool {
                while let entry = remaining.popFirst() {
                    guard !entry.minimized, let id = entry.id.serverID,
                          let window = windows[id], window.owningApplication?.processID == entry.pid else { continue }
                    let filter = SCContentFilter(desktopIndependentWindow: window)
                    let size = filter.contentRect.size
                    guard size.width >= 1, size.height >= 1 else { continue }
                    let scale = min(680 / size.width, 440 / size.height, CGFloat(filter.pointPixelScale))
                    let configuration = SCStreamConfiguration()
                    configuration.width = max(1, Int((size.width * scale).rounded()))
                    configuration.height = max(1, Int((size.height * scale).rounded()))
                    configuration.scalesToFit = true
                    configuration.ignoreShadowsSingleWindow = true
                    configuration.showsCursor = false
                    SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration) { image, _ in
                        continuation.yield((entry.id, image))
                    }
                    return true
                }
                return false
            }

            var inFlight = 0
            for _ in 0..<3 {
                guard enqueue() else { break }
                inFlight += 1
            }
            if inFlight == 0 { return }
            for await (id, image) in results {
                guard !Task.isCancelled else { return }
                if let image, case .server(let pid, let number) = id {
                    cache.setObject(image, forKey: cacheKey(pid: pid, id: number), cost: image.bytesPerRow * image.height)
                    update(id, image)
                }
                if !enqueue() { inFlight -= 1 }
                if inFlight == 0 { break }
            }
        }
    }

    private func cacheKey(pid: pid_t, id: CGWindowID) -> NSNumber {
        NSNumber(value: (UInt64(UInt32(bitPattern: pid)) << 32) | UInt64(id))
    }
}
