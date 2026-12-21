import AppKit
import SwiftUI

@main
enum Main {
    static func main() {
        if let code = CLI.run(CommandLine.arguments) { exit(code) }
        SourdineApp.main()
    }
}

struct SourdineApp: App {
    @NSApplicationDelegateAdaptor(Delegate.self) private var delegate
    @State private var model = Model.shared

    var body: some Scene {
        MenuBarExtra {
            PanelView(model: model)
        } label: {
            Image(systemName: Self.symbol(model.state))
                .accessibilityLabel(PanelView.headline(model.state))
        }
        .menuBarExtraStyle(.window)
    }

    static func symbol(_ state: Guard.Snapshot) -> String {
        if !state.asks.isEmpty { return "ear.trianglebadge.exclamationmark" }
        if state.listeners.contains(where: { $0.hears == .voice }) { return "ear.badge.waveform" }
        return "ear"
    }

    final class Delegate: NSObject, NSApplicationDelegate {
        func applicationDidFinishLaunching(_ notification: Notification) {
            // Two copies would fight over the same microphone.
            let mine = NSRunningApplication.current
            let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "").filter { $0 != mine }
            if !others.isEmpty { NSApp.terminate(nil); return }
            Model.shared.start()
        }
    }
}
