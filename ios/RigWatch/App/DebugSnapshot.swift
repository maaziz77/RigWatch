#if DEBUG && os(macOS)
import AppKit

/// Debug builds only: `-snapshot SECONDS` saves the main window as a PNG in the app's temporary folder after
/// SECONDS, then quits. The app draws its own window, so it needs no screen recording permission.
/// AppKit reads arguments as `-key value` pairs, so give every flag a value:
///     open RigWatch.app --args -snapshot 8 -demo YES
enum DebugSnapshot {
    static func scheduleIfRequested() {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-snapshot"), i + 1 < args.count, let delay = Double(args[i + 1]) else { return }
        let dir = FileManager.default.temporaryDirectory
        note("scheduled", in: dir)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            MainActor.assumeIsolated { capture(to: dir) }
        }
    }

    private static func note(_ text: String, in dir: URL) {
        try? text.write(to: dir.appendingPathComponent("rigwatch-snapshot.log"), atomically: true, encoding: .utf8)
    }

    @MainActor
    private static func capture(to dir: URL) {
        let windows = NSApp.windows.filter { $0.isVisible && $0.contentView != nil }
        let area = { (w: NSWindow) in w.frame.width * w.frame.height }
        note("""
            windows: \(NSApp.windows.map { "\($0.frame) visible=\($0.isVisible)" })
            running=\(NSApp.isRunning) active=\(NSApp.isActive) policy=\(NSApp.activationPolicy().rawValue) \
            screens=\(NSScreen.screens.count) delegate=\(String(describing: NSApp.delegate))
            """, in: dir)
        guard let window = windows.max(by: { area($0) < area($1) }), let view = window.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("rigwatch-snapshot.png"))
        NSApp.terminate(nil)
    }
}
#endif
