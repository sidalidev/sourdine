import SourdineCore
import SwiftUI

/// The window under the menu bar icon.
struct PanelView: View {
    @Bindable var model: Model

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.gap) {
            switch model.page {
            case .main: main
            case .history: HistoryView(model: model)
            case .app(let row): DossierView(model: model, row: row)
            case .sight(let sighting): DossierView(model: model, row: sighting.asRow, sighting: sighting)
            }
        }
        .padding(Tokens.padding)
        .frame(width: Tokens.panelWidth)
    }

    // MARK: Main page

    @ViewBuilder private var main: some View {
        let state = model.state
        let sight = model.sight
        header(state)

        if let stop = model.stop {
            Card(tint: .warning) {
                Text(StopCard.headline(stop)).font(Tokens.Text.name)
                Text(StopCard.detail(stop) + " It came back by itself.")
                    .font(Tokens.Text.small).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button("Got it") { model.dismissStop() }.buttonStyle(QuietButton())
            }
        }
        if model.keeperNeedsApproval {
            Card(tint: .slate) {
                Text("Let Sourdine start with your Mac").font(Tokens.Text.name)
                Text("macOS wants your OK for its keeper, the small part that starts Sourdine and brings it back if something stops it.")
                    .font(Tokens.Text.small).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button("Open Login Items") { model.approveKeeper() }.buttonStyle(MainButton())
            }
        }
        if state.choicesWereChanged || sight.choicesWereChanged {
            Card(tint: .warning) {
                Text("Another program changed your choices, so Sourdine threw them away. It asks about each app again.")
                    .font(Tokens.Text.small)
                Button("Got it") { model.acceptChangedChoices() }.buttonStyle(QuietButton())
            }
        }
        if let problem = state.problem ?? model.notice ?? sight.blind {
            Text(problem).font(Tokens.Text.small).foregroundStyle(Color.warning).fixedSize(horizontal: false, vertical: true)
        }

        if state.listeners.isEmpty {
            quiet("moon.zzz", "No app is listening to your microphone.")
        } else {
            Heading("Listening now")
            ForEach(state.listeners) { row in
                ListenerRow(row: row, driver: state.driver, guarding: state.guarding, choose: { model.decide(row, $0) }) { model.page = .app(row) }
            }
        }

        if sight.now.isEmpty {
            quiet("video.slash", "Camera off. Nobody is looking at your screen.")
        } else {
            Heading(sight.cameraOn ? "Camera and screen" : "Your screen")
            ForEach(sight.now) { sighting in
                SightRow(sighting: sighting, choose: { model.decide(sighting, $0) }) { model.page = .sight(sighting) }
            }
        }

        if state.guarding { microphoneCard(state) }

        // The ones in use right now are already above, with the same control.
        let others = state.rules.filter { rule in !state.listeners.contains { $0.identity.key == rule.identity.key } }
        let watchOthers = sight.rules.filter { rule in !sight.now.contains { $0.identity.key == rule.identity.key && $0.sensor == rule.sensor } }
        if !others.isEmpty || !watchOthers.isEmpty {
            Heading("Your choices")
            Scrolling(limit: Tokens.listHeight / 2, count: others.count + watchOthers.count) {
                VStack(spacing: Tokens.smallGap) {
                    ForEach(others) { rule in
                        RuleRow(rule: rule, last: state.visits.first { $0.key == rule.identity.key }.map { $0.end ?? Date() }, driver: state.driver,
                                choose: { model.set(rule, $0) }, forget: { model.forget(rule) })
                    }
                    ForEach(watchOthers) { rule in
                        WatchRuleRow(rule: rule, last: sight.visits.first { $0.key == rule.identity.key && $0.watched == rule.sensor }.map { $0.end ?? Date() },
                                     choose: { model.set(rule, $0) }, forget: { model.forget(rule) })
                    }
                }
            }
        }

        Divider()
        footer(state)
    }

    private func quiet(_ symbol: String, _ text: String) -> some View {
        HStack(spacing: Tokens.smallGap) {
            Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 18)
            Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .font(Tokens.Text.body)
        .padding(.vertical, 2)
    }

    private func header(_ state: Guard.Snapshot) -> some View {
        HStack(spacing: Tokens.gap) {
            RoundedRectangle(cornerRadius: Tokens.button, style: .continuous)
                .fill(Color.slateTile)
                .frame(width: Tokens.tile, height: Tokens.tile)
                .overlay { Image(systemName: "ear").font(.system(size: 17, weight: .semibold)).foregroundStyle(Color.cream) }
            VStack(alignment: .leading, spacing: 2) {
                Text("Sourdine").font(Tokens.Text.title)
                Text(Self.headline(state, model.sight)).font(Tokens.Text.small).foregroundStyle(.secondary)
            }
            Spacer()
            Toggle("Guard the microphone", isOn: Binding(get: { state.guarding }, set: { model.setGuarding($0) }))
                .toggleStyle(.switch).labelsHidden().tint(.slate)
                .help(state.guarding ? "Every new app hears silence until you choose" : "Sourdine only watches")
        }
    }

    static func headline(_ state: Guard.Snapshot, _ sight: Lookout.Snapshot) -> String {
        if sight.cameraOn {
            let users = sight.now.filter { $0.sensor == .camera && !$0.unknown }.map(\.identity.name)
            return users.count == 1 ? "Camera on: \(users[0])" : "Your camera is on"
        }
        return headline(state)
    }

    static func headline(_ state: Guard.Snapshot) -> String {
        if !state.guarding { return "Paused: apps hear you as usual" }
        let hearing = state.listeners.filter { $0.hears == .voice }
        if hearing.count == 1 { return "\(hearing[0].identity.name) hears you" }
        if hearing.count > 1 { return "\(hearing.count) apps hear you" }
        return state.listeners.isEmpty ? "Your microphone is quiet" : "Nobody hears you"
    }

    /// Everything between "not installed" and "ready".
    @ViewBuilder private func microphoneCard(_ state: Guard.Snapshot) -> some View {
        switch state.driver {
        case .ready: EmptyView()
        case .missing, .outdated:
            let missing = state.driver == .missing
            Card(tint: .slate) {
                Text(missing ? "Cut or jam one app at a time" : "Update the Sourdine microphone").font(Tokens.Text.name)
                Text(missing
                     ? "For now, cutting an app cuts the microphone for all of them. Add the Sourdine microphone and each app hears its own version: your voice, silence or a murmur."
                     : "This version of Sourdine needs a newer microphone.")
                    .font(Tokens.Text.small).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button { model.installMicrophone() } label: {
                    HStack(spacing: Tokens.smallGap) {
                        if model.installing { ProgressView().controlSize(.small) }
                        Text(missing ? "Add the Sourdine microphone" : "Update the microphone")
                    }
                }
                .buttonStyle(MainButton())
                .disabled(model.installing)
                Text("macOS asks for your password once.").font(Tokens.Text.tiny).foregroundStyle(.secondary)
            }
        case .waitingForPermission:
            Card(tint: model.microphoneRefused ? .warning : .slate) {
                Text("Sourdine needs the microphone").font(Tokens.Text.name)
                Text("Only to pass your voice on to the apps you allow, while they listen. Nothing is recorded.")
                    .font(Tokens.Text.small).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if model.microphoneRefused {
                    Button("Open microphone settings") { model.openMicrophoneSettings() }.buttonStyle(MainButton())
                }
            }
        case .checking:
            HStack(spacing: Tokens.smallGap) {
                ProgressView().controlSize(.small)
                Text("Checking the Sourdine microphone…").font(Tokens.Text.small).foregroundStyle(.secondary)
            }
        case .broken(let reason):
            Card(tint: .warning) {
                Text("The Sourdine microphone didn't pass its check").font(Tokens.Text.name)
                Text("With it, \(reason). Sourdine goes on without it: cutting an app cuts the microphone for all of them.")
                    .font(Tokens.Text.small).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: Tokens.smallGap) {
                    Button("Check again") { model.checkMicrophoneAgain() }.buttonStyle(QuietButton())
                    Button("Remove it") { model.removeMicrophone() }.buttonStyle(QuietButton()).disabled(model.installing)
                }
            }
        }
    }

    private func footer(_ state: Guard.Snapshot) -> some View {
        VStack(alignment: .leading, spacing: Tokens.smallGap) {
            if state.driver == .ready, let source = state.source {
                HStack {
                    Text("You speak into").foregroundStyle(.secondary)
                    Spacer()
                    Picker("You speak into", selection: Binding(get: { source.uid }, set: { model.setSource($0) })) {
                        ForEach(state.sources) { Text($0.name).tag($0.uid) }
                    }
                    .labelsHidden().pickerStyle(.menu).fixedSize()
                }
                .font(Tokens.Text.small)
            }
            HStack {
                Button { model.page = .history } label: { Label("History", systemImage: "clock") }
                    .buttonStyle(.borderless)
                Spacer()
                Menu {
                    Toggle("Open at login", isOn: Binding(get: { model.launchAtLogin }, set: { model.setLaunchAtLogin($0) }))
                    Toggle("Alert sound", isOn: $model.alertSound)
                    Divider()
                    Button("Check for updates") { Updater.shared.check(manual: true) }
                    if state.driver != .missing { Button("Remove the Sourdine microphone…") { model.removeMicrophone() } }
                    Link("How it works", destination: URL(string: "https://github.com/sidalidev/sourdine#how-it-works")!)
                    Divider()
                    Button("Quit Sourdine") { model.quitFromMenu() }
                } label: { Text("More") }
                    .menuStyle(.borderlessButton).fixedSize()
            }
            .font(Tokens.Text.small)
            switch Updater.shared.state {
            case .ready(let version):
                Button("Restart to use Sourdine \(version)") { Updater.shared.restart() }.buttonStyle(MainButton())
            case .checking, .downloading: Text("Checking for updates…").font(Tokens.Text.tiny).foregroundStyle(.secondary)
            case .idle:
                HStack {
                    Text("My privacy is my privacy")
                    Spacer()
                    Text("Version \(Model.version)")
                }
                .font(Tokens.Text.tiny).foregroundStyle(.tertiary)
            }
        }
    }
}

// MARK: - Rows

struct ListenerRow: View {
    let row: Guard.Row
    let driver: Guard.Driver
    let guarding: Bool
    let choose: (Choice) -> Void
    let open: () -> Void

    var body: some View {
        HStack(spacing: Tokens.gap) {
            Button(action: open) {
                HStack(spacing: Tokens.gap) {
                    AppIcon(path: row.identity.path, size: Tokens.appIcon)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(row.identity.name).font(Tokens.Text.name).lineLimit(1)
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            Text("\(Self.hearing(row)) · \(Spoken.duration(context.date.timeIntervalSince(row.since)))")
                                .font(Tokens.Text.tiny).foregroundStyle(row.hears == .voice ? Color.voiceText : .secondary).lineLimit(1)
                        }
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Find out more about \(row.identity.name)")
            Spacer(minLength: 0)
            if guarding { ChoicePicker(choice: row.choice, canJam: driver == .ready && !row.direct, pick: choose) }
        }
        .accessibilityElement(children: .contain)
    }

    static func hearing(_ row: Guard.Row) -> String {
        if row.outOfReach { return "Hears you, quit it to stop it" }
        if row.silencedByAnother { return "Silenced along with another app" }
        switch row.hears {
        case .voice: return "Hears your voice"
        case .silence: return "Hears silence"
        case .murmur: return "Hears a murmur"
        }
    }
}

struct RuleRow: View {
    let rule: Rule
    let last: Date?
    let driver: Guard.Driver
    let choose: (Choice) -> Void
    let forget: () -> Void

    var body: some View {
        HStack(spacing: Tokens.gap) {
            AppIcon(path: rule.identity.path, size: 22)
            VStack(alignment: .leading, spacing: 0) {
                Text(rule.identity.name).font(Tokens.Text.small).lineLimit(1)
                if let last { Text(Spoken.ago(last)).font(Tokens.Text.tiny).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 0)
            ChoicePicker(choice: rule.choice, canJam: driver == .ready, pick: choose)
        }
        .contextMenu { Button("Ask me again", action: forget) }
    }
}

/// Three ways to be heard, as one control: voice, silence, murmur.
struct ChoicePicker: View {
    let choice: Choice?
    var canJam = true
    let pick: (Choice) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Choice.allCases, id: \.self) { option in
                let on = choice == option
                Button { pick(option) } label: {
                    Image(systemName: option.symbol)
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 28, height: 22)
                        .foregroundStyle(on ? Color.white : .secondary)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(on ? option.color : .clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(option == .jam && !canJam)
                .opacity(option == .jam && !canJam ? 0.35 : 1)
                .help(option == .jam && !canJam ? "Jamming needs the app to listen to the Sourdine microphone" : option.help)
                .accessibilityLabel(option.title)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.quaternary.opacity(0.6)))
        .animation(Tokens.press, value: choice)
    }
}

extension Choice {
    var symbol: String {
        switch self {
        case .allow: "mic.fill"
        case .mute: "mic.slash.fill"
        case .jam: "waveform"
        }
    }

    var title: String {
        switch self {
        case .allow: "Allow"
        case .mute: "Mute"
        case .jam: "Jam"
        }
    }

    var help: String {
        switch self {
        case .allow: "Allow: it hears your voice"
        case .mute: "Mute: it hears silence"
        case .jam: "Jam: it hears a murmur that isn't you"
        }
    }

    var color: Color {
        switch self {
        case .allow: .voiceFill
        case .mute: .slateTile
        case .jam: .murmurFill
        }
    }
}

// MARK: - History

struct HistoryView: View {
    let model: Model

    private var visits: [Visit] { History.merged([model.state.visits, model.sight.visits].map(History.init(visits:))) }

    var body: some View {
        BackHeader(title: "History") { model.page = .main }
        if visits.isEmpty {
            Text("Nobody yet. Every app that listens, turns the camera on or takes pictures of your screen shows up here, with the time.")
                .font(Tokens.Text.body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } else {
            Scrolling(limit: Tokens.listHeight, count: visits.count * 2) {
                VStack(alignment: .leading, spacing: Tokens.smallGap) {
                    ForEach(days, id: \.day) { group in
                        Heading(Spoken.day(group.day))
                        ForEach(group.visits) { visit in
                            HStack(spacing: Tokens.smallGap) {
                                AppIcon(path: visit.path, size: 20)
                                    .overlay(alignment: .bottomTrailing) { if visit.watched != .microphone { SensorBadge(sensor: visit.watched, size: 11) } }
                                Text(visit.name).font(Tokens.Text.small).lineLimit(1)
                                Spacer(minLength: Tokens.smallGap)
                                outcome(visit)
                                Text(Spoken.visit(visit)).font(Tokens.Text.tiny).foregroundStyle(.secondary).monospacedDigit()
                            }
                        }
                    }
                }
            }
            HStack {
                Text("Kept 30 days, on this Mac only").font(Tokens.Text.tiny).foregroundStyle(.tertiary)
                Spacer()
                Button("Clear") { model.clearHistory() }.buttonStyle(.borderless).font(Tokens.Text.small)
            }
        }
    }

    private var days: [(day: Date, visits: [Visit])] {
        Dictionary(grouping: visits.prefix(300)) { Calendar.current.startOfDay(for: $0.start) }
            .map { ($0.key, $0.value) }.sorted { $0.0 > $1.0 }
    }

    @ViewBuilder private func outcome(_ visit: Visit) -> some View {
        if visit.watched == .microphone {
            Image(systemName: (visit.choice ?? .mute).symbol).font(Tokens.Text.tiny)
                .foregroundStyle(visit.choice == .allow ? Color.voiceText : .secondary)
                .help(visit.choice == .allow ? "It heard your voice" : visit.choice == .jam ? "It heard a murmur" : "It heard silence")
        } else {
            Image(systemName: visit.verdict == .block ? "hand.raised.fill" : visit.watched.symbol).font(Tokens.Text.tiny)
                .foregroundStyle(visit.verdict == .block ? Color.warning : .secondary)
                .help(visit.verdict == .block ? "Stopped by Sourdine" : visit.watched == .camera ? "Used the camera" : "Took pictures of the screen")
        }
    }
}

// MARK: - Pieces

struct AppIcon: View {
    let path: String
    let size: CGFloat

    var body: some View {
        Group {
            if path.isEmpty || !FileManager.default.fileExists(atPath: path) {
                Image(systemName: "questionmark.app.dashed").resizable().scaledToFit().foregroundStyle(.secondary)
            } else {
                Image(nsImage: Who.icon(path)).resizable().scaledToFit()
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct Heading: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(Tokens.Text.heading).foregroundStyle(.secondary).accessibilityAddTraits(.isHeader) }
}

struct BackHeader: View {
    let title: String
    let back: () -> Void
    var body: some View {
        HStack(spacing: Tokens.smallGap) {
            Button(action: back) { Image(systemName: "chevron.left").font(Tokens.Text.name).frame(width: 24, height: 24).contentShape(Rectangle()) }
                .buttonStyle(.plain).accessibilityLabel("Back").keyboardShortcut(.cancelAction)
            Text(title).font(Tokens.Text.title).lineLimit(1)
        }
    }
}

struct Card<Content: View>: View {
    let tint: Color
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.smallGap) { content }
            .padding(Tokens.gap)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Tokens.card, style: .continuous).fill(tint.opacity(0.12)))
    }
}

/// As tall as its content, up to a limit. The menu bar window sizes itself to what is inside.
struct Scrolling<Content: View>: View {
    let limit: CGFloat
    let count: Int
    @ViewBuilder let content: Content
    var body: some View {
        if CGFloat(count) * 30 > limit {
            ScrollView { content }.frame(height: limit)
        } else {
            content
        }
    }
}

struct MainButton: ButtonStyle {
    var color = Color.slateTile
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Tokens.Text.name).foregroundStyle(.white).lineLimit(1)
            .frame(maxWidth: .infinity).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: Tokens.button, style: .continuous).fill(color))
            .opacity(configuration.isPressed ? 0.8 : 1).scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(Tokens.press, value: configuration.isPressed)
    }
}

struct QuietButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Tokens.Text.small.weight(.medium)).foregroundStyle(Color.slate).lineLimit(1)
            .padding(.vertical, 6).padding(.horizontal, 12)
            .background(RoundedRectangle(cornerRadius: Tokens.button, style: .continuous).fill(Color.slate.opacity(0.14)))
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

/// Times the way people say them.
enum Spoken {
    static func duration(_ seconds: TimeInterval) -> String {
        let s = Int(max(0, seconds))
        if s < 60 { return "\(s) s" }
        if s < 3600 { return "\(s / 60) min" }
        return s % 3600 < 60 ? "\(s / 3600) h" : "\(s / 3600) h \(s % 3600 / 60) min"
    }

    static func ago(_ date: Date, now: Date = Date()) -> String {
        let s = now.timeIntervalSince(date)
        if s < 60 { return "Just now" }
        if s < 86_400 { return "\(duration(s)) ago" }
        let days = Int(s / 86_400)
        return days == 1 ? "Yesterday" : "\(days) days ago"
    }

    static func day(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) { return "Today" }
        if Calendar.current.isDateInYesterday(date) { return "Yesterday" }
        return date.formatted(.dateTime.weekday(.wide).day().month(.wide))
    }

    static func visit(_ visit: Visit) -> String {
        let time = visit.start.formatted(date: .omitted, time: .shortened)
        guard let end = visit.end else { return "\(time), now" }
        return "\(time), \(duration(end.timeIntervalSince(visit.start)))"
    }
}
