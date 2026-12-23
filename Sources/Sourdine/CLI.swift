import AppKit
import CoreAudio
import CryptoKit
import SourdineCore
import SwiftUI

/// Command line, used by the release script, the README pictures and curious people:
///   Sourdine --listeners                       who uses a microphone right now
///   Sourdine --sightings SECONDS               who uses the camera or takes pictures of the screen, live
///   Sourdine --check-update ZIP SIG VERSION    the check made before every update
///   Sourdine --pictures FOLDER                 the panel and the alert, as images
enum CLI {
    /// nil: not a command, start the app.
    static func run(_ arguments: [String]) -> Int32? {
        let args = Array(arguments.dropFirst())
        switch args.first {
        case "--version":
            print(Model.version)
            return 0
        case "--listeners":
            var found = false
            for process in HAL.processes {
                let microphones = HAL.inputs(process).map(HAL.name)
                guard !microphones.isEmpty else { continue }
                found = true
                let pid = HAL.pid(process)
                let who = Who.program(pid)
                print("\(who?.identity.name ?? "?") (\(pid)): \(microphones.joined(separator: ", "))")
                print("  \(who.map { AlertCard.signature($0.identity.trust) } ?? "?"), \(who?.identity.key ?? "?")")
                if let opener = who?.openedBy { print("  Opened by \(opener)") }
            }
            if !found { print("No app is listening.") }
            if let state = DriverLink()?.state { print("Sourdine microphone: \(state)") }
            return 0
        case "--sightings":
            // A lookout of its own, with a throwaway folder: your choices and history are left alone.
            let seconds = args.count > 1 ? Double(args[1]) ?? 30 : 30
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("sourdine-sightings-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: folder) }
            let lookout = Lookout(store: Store(folder: folder, sealKey: SymmetricKey(size: .bits256)))
            var said = Set<String>()
            lookout.onChange = { snapshot in
                var lines = ["camera: " + (snapshot.cameraOn ? "on (\(snapshot.cameras.joined(separator: ", ")))" : "off")]
                if let blind = snapshot.blind { lines.append("blind: \(blind)") }
                for s in snapshot.now {
                    lines.append("\(s.sensor.rawValue): \(s.identity.name) (\(s.pid)) \(AlertCard.signature(s.identity.trust))\(s.guessed ? ", a guess" : "")\(s.openedBy.map { ", opened by \($0)" } ?? "")")
                }
                for line in lines where !said.contains(line) {
                    print("\(Date().formatted(date: .omitted, time: .standard))  \(line)")
                    fflush(stdout)
                }
                said = Set(lines)
            }
            lookout.start()
            RunLoop.main.run(until: Date().addingTimeInterval(seconds))
            lookout.stop()
            return 0
        case "--check-update":
            guard args.count == 4, let sig = try? String(contentsOfFile: args[2], encoding: .utf8) else { return usage() }
            let work = FileManager.default.temporaryDirectory.appendingPathComponent("sourdine-check-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: work) }
            do {
                try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
                let app = try UpdateCheck.checkDownloaded(zip: URL(fileURLWithPath: args[1]), signature: sig, expectedVersion: args[3], workFolder: work)
                print("ok: \(app.lastPathComponent) \(args[3])")
                return 0
            } catch {
                print("refused: \((error as? LocalizedError)?.errorDescription ?? "\(error)")")
                return 1
            }
        case "--pictures":
            guard args.count == 2 else { return usage() }
            return MainActor.assumeIsolated { Pictures.render(to: URL(fileURLWithPath: args[1])) }
        case "--help":
            return usage()
        default:
            return nil
        }
    }

    private static func usage() -> Int32 {
        print("""
        Sourdine --listeners                      who uses a microphone right now
        Sourdine --sightings SECONDS              who uses the camera or takes pictures of the screen, live
        Sourdine --check-update ZIP SIG VERSION   check an update file
        Sourdine --pictures FOLDER                draw the panel and the alert
        Sourdine --version
        """)
        return 2
    }
}

/// The interface with made-up apps, drawn for the README and checked by eye before each release.
@MainActor
private enum Pictures {
    static func app(_ path: String, _ name: String, _ signer: String, pid: pid_t, choice: Choice?, hears: Guard.Hears, since: TimeInterval, direct: Bool = false) -> Guard.Row {
        Guard.Row(handle: name, pid: pid, identity: Identity(key: "team/X/\(name)", name: name, trust: .developer(signer), path: path), executable: path, openedBy: nil,
                  started: Date(timeIntervalSinceNow: -7200), since: Date(timeIntervalSinceNow: -since), listening: true, choice: choice, hears: hears,
                  direct: direct, silencedByAnother: false, outOfReach: false)
    }

    static func render(to folder: URL) -> Int32 {
        _ = NSApplication.shared
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let call = app("/System/Applications/FaceTime.app", "FaceTime", "Apple", pid: 10, choice: .allow, hears: .voice, since: 754)
        let browser = app("/Applications/Safari.app", "Safari", "Apple", pid: 11, choice: .jam, hears: .murmur, since: 42)
        let memo = app("/System/Applications/VoiceMemos.app", "Voice Memos", "Apple", pid: 12, choice: .mute, hears: .silence, since: 5)
        var stranger = app("/usr/bin/true", "update-helper", "", pid: 4242, choice: nil, hears: .silence, since: 1)
        stranger.identity.trust = .anonymous
        stranger.openedBy = "Terminal"
        let known = app("/System/Applications/QuickTime Player.app", "QuickTime Player", "Apple", pid: 13, choice: nil, hears: .silence, since: 1)

        var ready = Guard.Snapshot()
        ready.driver = .ready
        ready.listeners = [call, browser, memo]
        let notes = app("/System/Applications/Notes.app", "Notes", "Apple", pid: 14, choice: .allow, hears: .voice, since: 0)
        let chess = app("/System/Applications/Chess.app", "Chess", "Apple", pid: 15, choice: .mute, hears: .silence, since: 0)
        ready.rules = [chess, notes].map { Rule(identity: $0.identity, choice: $0.choice!, decided: Date()) }
        ready.source = .init(uid: "a", name: "MacBook Pro Microphone")
        ready.sources = [ready.source!]
        ready.visits = [
            Visit(name: "FaceTime", key: call.identity.key, path: call.identity.path, start: Date(timeIntervalSinceNow: -754), choice: .allow),
            Visit(name: "update-helper", key: "u", path: "/usr/bin/true", start: Date(timeIntervalSinceNow: -9000), end: Date(timeIntervalSinceNow: -8990), choice: nil),
            Visit(name: "Notes", key: notes.identity.key, path: notes.identity.path, start: Date(timeIntervalSinceNow: -90_000), end: Date(timeIntervalSinceNow: -89_000), choice: .allow),
            Visit(name: "Chess", key: chess.identity.key, path: chess.identity.path, start: Date(timeIntervalSinceNow: -180_000), end: Date(timeIntervalSinceNow: -179_990), choice: .mute),
        ]
        var bare = Guard.Snapshot()
        bare.driver = .missing

        // The camera and the screen.
        func seen(_ path: String, _ name: String, _ sensor: Sensor, pid: Int32, since: TimeInterval, verdict: Verdict?, trust: Trust = .apple) -> Sighting {
            let identity = Identity(key: "team/X/\(name)", name: name, trust: trust, path: path)
            return Sighting(handle: identity.key, pid: pid, sensor: sensor, identity: identity, openedBy: nil, since: Date(timeIntervalSinceNow: -since),
                            last: Date(timeIntervalSinceNow: -since / 2), active: true, verdict: verdict)
        }
        var sight = Lookout.Snapshot()
        sight.cameraOn = true
        sight.cameras = ["FaceTime HD Camera"]
        sight.now = [seen("/System/Applications/FaceTime.app", "FaceTime", .camera, pid: 10, since: 754, verdict: .allow),
                     seen("/System/Applications/QuickTime Player.app", "QuickTime Player", .screen, pid: 13, since: 60, verdict: .allow)]
        sight.rules = [WatchRule(identity: Identity(key: "team/X/Photo Booth", name: "Photo Booth", trust: .apple, path: "/System/Applications/Photo Booth.app"),
                                 sensor: .camera, verdict: .block, decided: Date())]
        sight.visits = [Visit(name: "FaceTime", key: "team/X/FaceTime", path: "/System/Applications/FaceTime.app", start: Date(timeIntervalSinceNow: -754),
                              choice: nil, sensor: .camera, verdict: .allow)]
        var camera = seen("/usr/bin/true", "update-helper", .camera, pid: 4242, since: 1, verdict: nil, trust: .anonymous)
        camera.openedBy = "Terminal"

        func panel(_ snapshot: Guard.Snapshot, _ page: Model.Page = .main, sight: Lookout.Snapshot = Lookout.Snapshot()) -> some View {
            let model = Model.shared
            model.show(snapshot)
            model.show(sight)
            model.page = page
            return PanelView(model: model)
        }
        var ok = true
        for scheme in [ColorScheme.light, .dark] {
            let suffix = scheme == .dark ? "-dark" : ""
            ok = draw(panel(ready, sight: sight), scheme, folder.appendingPathComponent("panel\(suffix).png")) && ok
            ok = draw(panel(bare), scheme, folder.appendingPathComponent("first\(suffix).png")) && ok
            ok = draw(panel(ready, .history, sight: sight), scheme, folder.appendingPathComponent("history\(suffix).png")) && ok
            ok = draw(SightCard(sighting: camera, choose: { _, _ in }, dismiss: {}, settings: {}), scheme, folder.appendingPathComponent("camera\(suffix).png")) && ok
            ok = draw(StopCard(stop: Keeper.Stop(at: Date(), by: "update-helper", byPath: "/usr/bin/true", signal: 15, forced: false), count: 1, dismiss: {}),
                      scheme, folder.appendingPathComponent("stopped\(suffix).png")) && ok
            ok = draw(AlertCard(row: stranger, driver: .ready, choose: { _, _ in }, dismiss: {}), scheme, folder.appendingPathComponent("alert\(suffix).png")) && ok
            ok = draw(AlertCard(row: known, driver: .missing, silenced: ["FaceTime"], choose: { _, _ in }, dismiss: {}), scheme, folder.appendingPathComponent("alert-known\(suffix).png")) && ok
        }
        return ok ? 0 : 1
    }

    /// Through a real window: menus, switches and materials don't draw anywhere else.
    static func draw(_ view: some View, _ scheme: ColorScheme, _ file: URL) -> Bool {
        let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, scheme))
        let size = host.fittingSize
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        guard let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2), bitsPerSample: 8, samplesPerPixel: 4,
                                           hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return false }
        image.size = size
        host.cacheDisplay(in: host.bounds, to: image)
        guard let png = image.representation(using: .png, properties: [:]) else { return false }
        return (try? png.write(to: file)) != nil
    }
}
