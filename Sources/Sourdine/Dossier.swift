import AppKit
import SourdineCore
import SwiftUI

/// Everything your Mac knows about a program, gathered on demand. Nothing is looked up online.
struct Dossier: Equatable, Sendable {
    struct Connection: Hashable, Sendable {
        var address: String
        var port: String
    }

    var installed: Date?
    var downloadedWith: String?
    var startsByItself: [String] = []
    var connections: [Connection] = []

    static func gather(_ row: Guard.Row) -> Dossier {
        var d = Dossier()
        let path = row.identity.path
        guard !path.isEmpty else { return d }
        let url = URL(fileURLWithPath: path)
        d.installed = try? url.resourceValues(forKeys: [.creationDateKey]).creationDate
        if let quarantine = try? url.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties {
            d.downloadedWith = quarantine[kLSQuarantineAgentNameKey as String] as? String
        }
        d.startsByItself = launchItems(mentioning: path)
        d.connections = connections(of: family(of: row))
        return d
    }

    /// Launch agents and daemons that start this program without you.
    private static func launchItems(mentioning path: String) -> [String] {
        let folders = [NSHomeDirectory() + "/Library/LaunchAgents", "/Library/LaunchAgents", "/Library/LaunchDaemons"]
        return folders.flatMap { folder -> [String] in
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
            return names.filter { name in
                guard name.hasSuffix(".plist"), let plist = NSDictionary(contentsOfFile: folder + "/" + name) else { return false }
                let program = plist["Program"] as? String, arguments = plist["ProgramArguments"] as? [String] ?? []
                return ([program].compactMap { $0 } + arguments).contains { $0 == path || $0.hasPrefix(path + "/") }
            }
        }
    }

    /// The program and its helpers: a browser listens in one process and talks to the network in another.
    private static func family(of row: Guard.Row) -> [pid_t] {
        guard row.identity.isApp else { return [row.pid] }
        var pids = [pid_t](repeating: 0, count: 8192)
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        return pids.prefix(Int(max(0, count))).filter { $0 > 0 && (Who.path($0)?.hasPrefix(row.identity.path + "/") ?? false) }
    }

    private static func connections(of pids: [pid_t]) -> [Connection] {
        guard !pids.isEmpty else { return [] }
        let lsof = Process()
        lsof.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        lsof.arguments = ["-nP", "-i", "-a", "-p", pids.map(String.init).joined(separator: ","), "-Fn"]
        let pipe = Pipe()
        lsof.standardOutput = pipe
        lsof.standardError = FileHandle.nullDevice
        guard (try? lsof.run()) != nil else { return [] }
        let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        lsof.waitUntilExit()
        return parse(text)
    }

    static func parse(_ lsof: String) -> [Connection] {
        var seen = Set<Connection>()
        for line in lsof.split(separator: "\n") where line.hasPrefix("n") {
            guard let arrow = line.range(of: "->") else { continue }
            let remote = line[arrow.upperBound...]
            guard let colon = remote.lastIndex(of: ":") else { continue }
            let address = remote[..<colon].trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            if address.hasPrefix("127.") || address == "::1" || address == "localhost" { continue }
            seen.insert(Connection(address: address, port: String(remote[remote.index(after: colon)...])))
        }
        return seen.sorted { ($0.address, $0.port) < ($1.address, $1.port) }
    }

    /// For a bug report, a security forum or a colleague.
    func report(_ row: Guard.Row) -> String {
        var lines = [
            "\(row.identity.name) (process \(row.pid))",
            AlertCard.signature(row.identity.trust),
            "Path: \(row.identity.path)",
        ]
        if row.executable != row.identity.path { lines.append("Listens through: \(row.executable)") }
        lines.append("Identity: \(row.identity.key)")
        if let opener = row.openedBy { lines.append("Opened by: \(opener)") }
        if let started = row.started { lines.append("Running since: \(started.formatted(date: .abbreviated, time: .standard))") }
        let watched = row.handle.hasPrefix("camera/") || row.handle.hasPrefix("screen/")
        lines.append("\(watched ? "Seen since" : "Listening since"): \(row.since.formatted(date: .abbreviated, time: .standard))")
        if let installed { lines.append("On this Mac since: \(installed.formatted(date: .abbreviated, time: .shortened))") }
        if let downloadedWith { lines.append("Downloaded with: \(downloadedWith)") }
        lines.append("Starts by itself: \(startsByItself.isEmpty ? "no" : startsByItself.joined(separator: ", "))")
        lines.append("Connected to: \(connections.isEmpty ? "nothing" : connections.map { "\($0.address) port \($0.port)" }.joined(separator: ", "))")
        return lines.joined(separator: "\n")
    }
}

/// The page about one app, in the panel or in its own window.
struct DossierView: View {
    let model: Model
    let row: Guard.Row
    /// When it is about the camera or the screen instead of the microphone.
    var sighting: Sighting? = nil
    var inPanel = true
    @State private var dossier: Dossier?
    @State private var copied = false

    /// The latest state of the same app, while it is still around.
    private var now: Guard.Row { model.state.listeners.first { $0.handle == row.handle } ?? model.state.asks.first { $0.handle == row.handle } ?? row }

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.gap) {
            if inPanel { BackHeader(title: row.identity.name) { model.page = .main } }
            HStack(spacing: Tokens.gap) {
                AppIcon(path: row.identity.path, size: Tokens.alertIcon)
                VStack(alignment: .leading, spacing: 3) {
                    if !inPanel { Text(row.identity.name).font(Tokens.Text.alertTitle) }
                    Label(AlertCard.signature(row.identity.trust), systemImage: row.identity.trust.canBeRemembered ? "checkmark.seal" : "exclamationmark.triangle.fill")
                        .font(Tokens.Text.small).foregroundStyle(row.identity.trust.canBeRemembered ? .secondary : Color.warning)
                    if let sighting {
                        Text(sighting.headline).font(Tokens.Text.small).foregroundStyle(.secondary)
                    } else {
                        Text(model.state.listeners.contains { $0.handle == row.handle } ? ListenerRow.hearing(now) : "Not listening any more")
                            .font(Tokens.Text.small).foregroundStyle(now.hears == .voice ? Color.voiceText : .secondary)
                    }
                }
                Spacer(minLength: 0)
                if let sighting {
                    let current = model.sight.rules.first { $0.identity.key == sighting.identity.key && $0.sensor == sighting.sensor }?.verdict ?? sighting.verdict
                    VerdictPicker(verdict: current, sensor: sighting.sensor, canBlock: sighting.canBeBlocked) { model.decide(sighting, $0) }
                } else {
                    ChoicePicker(choice: model.state.rules.first { $0.identity.key == row.identity.key }?.choice ?? now.choice,
                                 canJam: model.state.driver == .ready && !now.direct) { model.decide(now, $0) }
                }
            }
            VStack(alignment: .leading, spacing: Tokens.smallGap) {
                fact("Where", row.identity.path)
                if sighting == nil, row.executable != row.identity.path, !row.executable.isEmpty { fact("Listens through", (row.executable as NSString).lastPathComponent) }
                if let opener = row.openedBy { fact("Opened by", opener) }
                if let started = row.started { fact("Running", "since \(started.formatted(date: .abbreviated, time: .shortened))") }
                if let dossier {
                    if let installed = dossier.installed { fact("On this Mac", "since \(installed.formatted(date: .abbreviated, time: .omitted))") }
                    if let agent = dossier.downloadedWith { fact("Downloaded with", agent) }
                    fact("Starts by itself", dossier.startsByItself.isEmpty ? "No" : dossier.startsByItself.joined(separator: "\n"))
                    fact("Connected to", dossier.connections.isEmpty ? "Nothing right now"
                         : dossier.connections.prefix(6).map { "\($0.address), port \($0.port)" }.joined(separator: "\n")
                            + (dossier.connections.count > 6 ? "\nand \(dossier.connections.count - 6) more" : ""))
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            HStack(spacing: Tokens.smallGap) {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: row.identity.path)]) }.disabled(row.identity.path.isEmpty)
                Button(copied ? "Copied" : "Copy report") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString((dossier ?? Dossier()).report(now), forType: .string)
                    copied = true
                }
                Spacer()
                Button("Quit it") { model.quit(now) }
            }
            .buttonStyle(QuietButton())
        }
        .task(id: row.handle) {
            let row = row
            dossier = await Task.detached { Dossier.gather(row) }.value
        }
    }

    private func fact(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Tokens.gap) {
            Text(title).foregroundStyle(.secondary).frame(width: 100, alignment: .leading)
            Text(value).textSelection(.enabled).lineLimit(8).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .font(Tokens.Text.small)
        .accessibilityElement(children: .combine)
    }
}

/// "Investigate" in an alert opens the same page in a window: the alert stays where it is.
@MainActor
enum DossierWindow {
    private static var windows: [String: NSWindow] = [:]

    static func open(_ row: Guard.Row, sighting: Sighting? = nil) {
        if let window = windows[row.handle] { window.orderFrontRegardless(); return }
        let content = DossierView(model: .shared, row: row, sighting: sighting, inPanel: false).padding(20).frame(width: 440)
        let window = NSWindow(contentViewController: NSHostingController(rootView: content))
        window.title = row.identity.name
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.center()
        windows[row.handle] = window
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in
            MainActor.assumeIsolated { windows[row.handle] = nil }
        }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }
}
