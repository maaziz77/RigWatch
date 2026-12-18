import SwiftUI

@main
struct RigWatchApp: App {
    @State private var store: PCStore

    init() {
        Theme.registerFonts()
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-resetState") { PCStore.resetSaved() }
        _store = State(initialValue: PCStore(demo: args.contains("-demo")))
        #if DEBUG && os(macOS)
        DebugSnapshot.scheduleIfRequested()
        #endif
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(store)
                .preferredColorScheme(.dark)
        }
        #if os(macOS)
        .defaultSize(width: 1440, height: 920)
        .windowResizability(.contentMinSize)
        .windowToolbarStyle(.unifiedCompact(showsTitle: false))
        #endif
    }
}
