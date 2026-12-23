import AppKit
import SourdineCore
import SwiftUI

/// The alert: a small window under the menu bar, on every space, that never takes the keyboard.
/// Not a notification: those can be silenced, grouped or missed.
@MainActor
final class AlertWindow {
    let panel: NSPanel

    /// The first click must work: nobody should have to click twice to cut a spy.
    private final class Host<Content: View>: NSHostingView<Content> {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }

    private final class Panel: NSPanel {
        override var canBecomeKey: Bool { true }
    }

    init(model: Model) {
        panel = Panel(contentRect: .zero, styleMask: [.nonactivatingPanel, .fullSizeContentView, .borderless], backing: .buffered, defer: true)
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        let host = Host(rootView: AlertStack(model: model))
        host.sizingOptions = [.intrinsicContentSize]
        panel.contentView = host
        panel.title = "Sourdine alert"
    }

    func show() {
        // Let SwiftUI measure the new content first.
        DispatchQueue.main.async { [panel] in
            guard let content = panel.contentView else { return }
            content.layoutSubtreeIfNeeded()
            let size = content.fittingSize
            let screen = NSScreen.main ?? NSScreen.screens.first
            guard let area = screen?.visibleFrame else { return }
            panel.setFrame(NSRect(x: area.maxX - size.width - 12, y: area.maxY - size.height - 8, width: size.width, height: size.height), display: true)
            panel.orderFrontRegardless()
        }
    }

    func hide() { panel.orderOut(nil) }
}

private struct AlertStack: View {
    let model: Model

    var body: some View {
        let mic = Array(model.state.asks.prefix(3))
        let sights = Array(model.sight.asks.prefix(max(0, 3 - mic.count)))
        let total = model.state.asks.count + model.sight.asks.count
        VStack(spacing: Tokens.smallGap) {
            if let stop = model.stop {
                StopCard(stop: stop, count: model.stopCount) { model.dismissStop() }
            }
            ForEach(mic) { row in
                AlertCard(row: row, driver: model.state.driver, silenced: model.state.listeners.filter(\.silencedByAnother).map(\.identity.name),
                          choose: { model.decide(row, $0, onlyThisTime: $1) }, dismiss: { model.dismiss(row) })
            }
            ForEach(sights) { sighting in
                SightCard(sighting: sighting, choose: { model.decide(sighting, $0, onlyThisTime: $1) }, dismiss: { model.dismiss(sighting) },
                          settings: { model.openPrivacySettings(sighting.sensor) })
            }
            if total > mic.count + sights.count {
                Text("and \(total - mic.count - sights.count) more").font(Tokens.Text.tiny).foregroundStyle(.secondary)
            }
        }
        .fixedSize()
        .onChange(of: total) { AlertStack.resize() }
        .onChange(of: model.stop?.id) { AlertStack.resize() }
    }

    /// Keeps the window's top edge in place when a card leaves.
    private static func resize() {
        DispatchQueue.main.async {
            guard let window = NSApp.windows.first(where: { $0.title == "Sourdine alert" }), window.isVisible, let content = window.contentView else { return }
            let size = content.fittingSize, frame = window.frame
            window.setFrame(NSRect(x: frame.maxX - size.width, y: frame.maxY - size.height, width: size.width, height: size.height), display: true)
        }
    }
}

struct AlertCard: View {
    let row: Guard.Row
    let driver: Guard.Driver
    /// Allowed apps that went silent along with this one.
    var silenced: [String] = []
    let choose: (Choice, _ onlyThisTime: Bool) -> Void
    let dismiss: () -> Void
    @State private var onlyThisTime = false

    private var known: Bool { row.identity.trust.canBeRemembered }
    private var canJam: Bool { driver == .ready && !row.direct }

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.gap) {
            HStack(alignment: .top, spacing: Tokens.gap) {
                AppIcon(path: row.identity.path, size: Tokens.alertIcon)
                VStack(alignment: .leading, spacing: 3) {
                    Text(row.listening ? "\(row.identity.name) is trying to listen" : "\(row.identity.name) tried to listen")
                        .font(Tokens.Text.alertTitle).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    Label(Self.signature(row.identity.trust), systemImage: known ? "checkmark.seal" : "exclamationmark.triangle.fill")
                        .font(Tokens.Text.small).foregroundStyle(known ? .secondary : Color.warning)
                    if let opener = row.openedBy { Text("Opened by \(opener)").font(Tokens.Text.small).foregroundStyle(.secondary) }
                }
                Spacer(minLength: 0)
                Button(action: dismiss) { Image(systemName: "xmark").font(Tokens.Text.tiny.weight(.semibold)).frame(width: 22, height: 22).contentShape(Rectangle()) }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Decide later: it keeps hearing silence").accessibilityLabel("Decide later")
            }
            Text(message).font(Tokens.Text.body).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Tokens.smallGap) {
                button(.allow)
                button(.mute)
                button(.jam).disabled(!canJam).opacity(canJam ? 1 : 0.4)
                    .help(canJam ? Choice.jam.help : driver == .ready
                        ? "It uses the microphone directly. Choose Sourdine as the microphone in its settings to jam it."
                        : "Add the Sourdine microphone to jam one app")
            }
            HStack {
                if known {
                    Toggle("Only until it quits", isOn: $onlyThisTime).toggleStyle(.checkbox)
                } else {
                    Text("Sourdine will ask again next time.").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Investigate") { DossierWindow.open(row) }.buttonStyle(.borderless)
            }
            .font(Tokens.Text.small)
        }
        .padding(Tokens.padding)
        .frame(width: Tokens.alertWidth)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(.primary.opacity(0.08)))
    }

    private var message: String {
        if row.outOfReach { return "It listens through a headset Sourdine can't hold, so it hears you. Quit it if you don't want that." }
        if !silenced.isEmpty { return "It hears nothing until you choose. \(silenced.joined(separator: " and ")) can't hear you either in the meantime." }
        return row.listening ? "It hears nothing until you choose." : "It heard nothing. What should it hear next time?"
    }

    private func button(_ choice: Choice) -> some View {
        Button { choose(choice, onlyThisTime) } label: { Label(choice.title, systemImage: choice.symbol) }
            .buttonStyle(MainButton(color: choice.color)).help(choice.help)
    }

    static func signature(_ trust: Trust) -> String {
        switch trust {
        case .apple: "Part of macOS"
        case .developer(let name): name == "the App Store" ? "From the App Store" : "Signed by \(name)"
        case .anonymous: "Not signed by a known developer"
        case .broken: "Its signature is missing or broken"
        }
    }
}
