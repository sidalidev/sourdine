import SourdineCore
import SwiftUI

// The camera and the screen in the interface: rows for the panel, cards for the alert.

extension Sensor {
    var symbol: String {
        switch self {
        case .microphone: "mic.fill"
        case .camera: "video.fill"
        case .screen: "rectangle.dashed.badge.record"
        }
    }

    var noun: String {
        switch self {
        case .microphone: "microphone"
        case .camera: "camera"
        case .screen: "screen"
        }
    }
}

extension Verdict {
    var title: String {
        switch self {
        case .allow: "Allow"
        case .block: "Block"
        }
    }

    var symbol: String {
        switch self {
        case .allow: "checkmark"
        case .block: "hand.raised.fill"
        }
    }

    var color: Color {
        switch self {
        case .allow: .voiceFill
        case .block: .blockFill
        }
    }

    func help(_ sensor: Sensor) -> String {
        switch self {
        case .allow: "Allow: no alert next time"
        case .block: sensor == .camera
            ? "Block: Sourdine quits it now and each time it turns the camera on, and macOS asks you again before giving it the camera"
            : "Block: Sourdine quits it now and each time it takes a picture of the screen, and macOS asks you again before letting it"
        }
    }
}

extension Sighting {
    /// "Meet turned on your camera", as the alert says it.
    var headline: String {
        if unknown { return active ? "An app turned on your camera" : "An app used your camera" }
        let name = identity.name
        if stopped { return sensor == .camera ? "\(name) tried to use your camera" : "\(name) tried to see your screen" }
        switch sensor {
        case .camera: return active ? "\(name) turned on your camera" : "\(name) used your camera"
        case .screen: return active ? "\(name) is taking pictures of your screen" : "\(name) took pictures of your screen"
        case .microphone: return "\(name) is listening"
        }
    }

    /// One line for the rows of the panel.
    func status(now: Date) -> String {
        if stopped { return "Stopped by Sourdine \(Spoken.ago(last, now: now).lowercased())" }
        switch sensor {
        case .camera: return "Camera on · \(Spoken.duration(now.timeIntervalSince(since)))"
        case .screen: return "Sees your screen · \(Spoken.ago(last, now: now).lowercased())"
        case .microphone: return ""
        }
    }

    /// Blocking stops a process: never one of macOS itself.
    var canBeBlocked: Bool { !unknown && !(identity.trust == .apple && !identity.isApp) }

    /// The same facts as a listener, for the Investigate page.
    var asRow: Guard.Row {
        Guard.Row(handle: "\(sensor.rawValue)/\(handle)", pid: pid, identity: identity, executable: identity.path, openedBy: openedBy,
                  started: nil, since: since, listening: active, choice: nil, hears: .silence, direct: false, silencedByAnother: false, outOfReach: false)
    }
}

/// Allow or block, as one control.
struct VerdictPicker: View {
    let verdict: Verdict?
    let sensor: Sensor
    var canBlock = true
    let pick: (Verdict) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Verdict.allCases, id: \.self) { option in
                let on = verdict == option
                Button { pick(option) } label: {
                    Image(systemName: option.symbol)
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 42, height: 22)
                        .foregroundStyle(on ? Color.white : .secondary)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(on ? option.color : .clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(option == .block && !canBlock)
                .opacity(option == .block && !canBlock ? 0.35 : 1)
                .help(option == .block && !canBlock ? "Part of macOS: Sourdine doesn't stop it" : option.help(sensor))
                .accessibilityLabel(option.title)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.quaternary.opacity(0.6)))
        .animation(Tokens.press, value: verdict)
    }
}

/// An app using the camera, or taking pictures of the screen, in the panel.
struct SightRow: View {
    let sighting: Sighting
    let choose: (Verdict) -> Void
    let open: () -> Void

    var body: some View {
        HStack(spacing: Tokens.gap) {
            Button(action: open) {
                HStack(spacing: Tokens.gap) {
                    AppIcon(path: sighting.identity.path, size: Tokens.appIcon)
                        .overlay(alignment: .bottomTrailing) { SensorBadge(sensor: sighting.sensor) }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(sighting.unknown ? "An app" : sighting.identity.name).font(Tokens.Text.name).lineLimit(1)
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            Text(sighting.status(now: context.date) + (sighting.guessed && !sighting.unknown ? " · a guess" : ""))
                                .font(Tokens.Text.tiny).foregroundStyle(sighting.stopped ? Color.warning : .secondary).lineLimit(1)
                        }
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(sighting.unknown)
            .help(sighting.unknown ? "macOS didn't say which app" : "Find out more about \(sighting.identity.name)")
            Spacer(minLength: 0)
            if !sighting.unknown {
                VerdictPicker(verdict: sighting.verdict, sensor: sighting.sensor, canBlock: sighting.canBeBlocked, pick: choose)
            }
        }
        .accessibilityElement(children: .contain)
    }
}

/// A choice for the camera or the screen, in "Your choices".
struct WatchRuleRow: View {
    let rule: WatchRule
    let last: Date?
    let choose: (Verdict) -> Void
    let forget: () -> Void

    var body: some View {
        HStack(spacing: Tokens.gap) {
            AppIcon(path: rule.identity.path, size: 22)
                .overlay(alignment: .bottomTrailing) { SensorBadge(sensor: rule.sensor, size: 12) }
            VStack(alignment: .leading, spacing: 0) {
                Text(rule.identity.name).font(Tokens.Text.small).lineLimit(1)
                Text(last.map { "\(rule.sensor == .camera ? "Camera" : "Screen"), \(Spoken.ago($0).lowercased())" } ?? (rule.sensor == .camera ? "Camera" : "Screen"))
                    .font(Tokens.Text.tiny).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            VerdictPicker(verdict: rule.verdict, sensor: rule.sensor, canBlock: !(rule.identity.trust == .apple && !rule.identity.isApp), pick: choose)
        }
        .contextMenu { Button("Ask me again", action: forget) }
    }
}

struct SensorBadge: View {
    let sensor: Sensor
    var size: CGFloat = 15

    var body: some View {
        Image(systemName: sensor.symbol)
            .font(.system(size: size * 0.5, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Circle().fill(Color.slateTile))
            .overlay(Circle().strokeBorder(.background, lineWidth: 1.5))
            .offset(x: 3, y: 3)
            .accessibilityLabel(sensor.noun)
    }
}

// MARK: - Alerts

struct SightCard: View {
    let sighting: Sighting
    let choose: (Verdict, _ onlyThisTime: Bool) -> Void
    let dismiss: () -> Void
    let settings: () -> Void
    @State private var onlyThisTime = false

    private var known: Bool { sighting.identity.trust.canBeRemembered }

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.gap) {
            HStack(alignment: .top, spacing: Tokens.gap) {
                ZStack {
                    if sighting.unknown {
                        RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.slateTile)
                            .overlay { Image(systemName: "video.fill").font(.system(size: 20, weight: .semibold)).foregroundStyle(Color.cream) }
                    } else {
                        AppIcon(path: sighting.identity.path, size: Tokens.alertIcon)
                            .overlay(alignment: .bottomTrailing) { SensorBadge(sensor: sighting.sensor, size: 20) }
                    }
                }
                .frame(width: Tokens.alertIcon, height: Tokens.alertIcon)
                VStack(alignment: .leading, spacing: 3) {
                    Text(sighting.headline).font(Tokens.Text.alertTitle).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    if !sighting.unknown {
                        Label(AlertCard.signature(sighting.identity.trust), systemImage: known ? "checkmark.seal" : "exclamationmark.triangle.fill")
                            .font(Tokens.Text.small).foregroundStyle(known ? .secondary : Color.warning)
                        if let opener = sighting.openedBy { Text("Opened by \(opener)").font(Tokens.Text.small).foregroundStyle(.secondary) }
                    }
                }
                Spacer(minLength: 0)
                Button(action: dismiss) { Image(systemName: "xmark").font(Tokens.Text.tiny.weight(.semibold)).frame(width: 22, height: 22).contentShape(Rectangle()) }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Decide later").accessibilityLabel("Decide later")
            }
            Text(message).font(Tokens.Text.body).fixedSize(horizontal: false, vertical: true)
            if sighting.unknown {
                Button("See which apps may use the camera", action: settings).buttonStyle(MainButton())
            } else {
                HStack(spacing: Tokens.smallGap) {
                    button(.allow)
                    button(.block).disabled(!sighting.canBeBlocked).opacity(sighting.canBeBlocked ? 1 : 0.4)
                }
                HStack {
                    if known {
                        Toggle("Only until it quits", isOn: $onlyThisTime).toggleStyle(.checkbox)
                    } else {
                        Text("Its signature proves nothing: Sourdine asks again next time.").foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Investigate") { DossierWindow.open(sighting.asRow, sighting: sighting) }.buttonStyle(.borderless)
                }
                .font(Tokens.Text.small)
            }
        }
        .padding(Tokens.padding)
        .frame(width: Tokens.alertWidth)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(.primary.opacity(0.08)))
    }

    private var message: String {
        if sighting.unknown {
            return "macOS didn't say which app this time. The ones allowed to use the camera are in System Settings."
        }
        if sighting.stopped {
            return "You had blocked it. It tried again and Sourdine quit it."
        }
        let guess = sighting.guessed ? " Sourdine's best guess: macOS didn't say who this time." : ""
        switch sighting.sensor {
        case .camera:
            return (sighting.active ? "It sees you right now. Allow it, or Block: Sourdine quits it now and every time it tries again." : "It has stopped. Allow it next time, or Block it.") + guess
        case .screen:
            return "It can see everything on your screen. Allow it, or Block: Sourdine quits it now and every time it tries again."
        case .microphone:
            return ""
        }
    }

    private func button(_ verdict: Verdict) -> some View {
        Button { choose(verdict, onlyThisTime) } label: { Label(verdict.title, systemImage: verdict.symbol) }
            .buttonStyle(MainButton(color: verdict.color)).help(verdict.help(sighting.sensor))
    }
}

/// Something stopped Sourdine, and its keeper brought it back.
struct StopCard: View {
    let stop: Keeper.Stop
    let count: Int
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.gap) {
            HStack(alignment: .top, spacing: Tokens.gap) {
                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.blockFill)
                    .frame(width: Tokens.alertIcon, height: Tokens.alertIcon)
                    .overlay { Image(systemName: "exclamationmark.shield.fill").font(.system(size: 22, weight: .semibold)).foregroundStyle(.white) }
                VStack(alignment: .leading, spacing: 3) {
                    Text(StopCard.headline(stop)).font(Tokens.Text.alertTitle).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    Text(StopCard.detail(stop)).font(Tokens.Text.small).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            Text(count > 1 ? "It happened \(count) times. Sourdine came back by itself each time." : "Sourdine came back by itself.")
                .font(Tokens.Text.body).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Tokens.smallGap) {
                if let path = stop.byPath {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }.buttonStyle(QuietButton())
                }
                Spacer()
                Button("Got it", action: dismiss).buttonStyle(QuietButton())
            }
        }
        .padding(Tokens.padding)
        .frame(width: Tokens.alertWidth)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(.primary.opacity(0.08)))
    }

    static func headline(_ stop: Keeper.Stop) -> String {
        if let by = stop.by { return "\(by) stopped Sourdine" }
        return "Something stopped Sourdine"
    }

    static func detail(_ stop: Keeper.Stop) -> String {
        let when = stop.at.formatted(date: Calendar.current.isDateInToday(stop.at) ? .omitted : .abbreviated, time: .shortened)
        if stop.forced { return "Around \(when), without a warning: it was forced to quit, or it crashed." }
        return "At \(when), with a signal to quit. If it wasn't you, find out what that program is."
    }
}
