import AppKit
import Darwin
import ServiceManagement
import SourdineCore
import SourdineSignals

/// The app's side of the keeper: the notes it leaves for it, the signals it notices, and the keeper's
/// place among the login items. The keeper itself is a small program inside the app (SourdineKeeper).
@MainActor
enum KeeperLink {
    static let agent = SMAppService.agent(plistName: "\(Keeper.label).plist")
    private static let aliveNote = "alive.json", quitNote = "quit.json", stopNote = "stopped.json", stopsNote = "stops.json"
    private static let store = Store()
    private static var started = Date()
    private static var heartbeat: Timer?
    private static var signals: DispatchSourceRead?

    /// This login session. A note from another one means you logged out or restarted, not that someone stopped Sourdine.
    nonisolated static var session: Int32 {
        var info = auditinfo_addr()
        return getaudit_addr(&info, Int32(MemoryLayout<auditinfo_addr>.size)) == 0 ? info.ai_asid : 0
    }

    // MARK: Notes

    /// At start: was the previous run stopped without you? Then leave a note of our own, kept fresh.
    static func begin() -> Keeper.Stop? {
        let stop = Keeper.stop(previous: store.read(Keeper.Alive.self, aliveNote), recorded: store.read(Keeper.Stop.self, stopNote), session: session)
        store.remove(stopNote)
        store.remove(quitNote)
        if let stop {
            var stops = store.read([Keeper.Stop].self, stopsNote) ?? []
            stops.insert(stop, at: 0)
            store.write(Array(stops.prefix(20)), stopsNote)
        }
        started = Date()
        beat()
        heartbeat = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in MainActor.assumeIsolated { beat() } }
        watchSignals()
        return stop
    }

    /// Every stop you haven't looked at yet, newest first.
    static var stops: [Keeper.Stop] { store.read([Keeper.Stop].self, stopsNote) ?? [] }
    static func forgetStops() { store.remove(stopsNote) }

    private static func beat() {
        store.write(Keeper.Alive(pid: getpid(), session: session, started: started, beat: Date()), aliveNote)
    }

    /// Quitting normally, whatever asked for it: nothing to report next time.
    static func end() {
        heartbeat?.invalidate()
        store.remove(aliveNote)
    }

    /// "Quit Sourdine" in the menu: the keeper leaves it alone until your next session.
    static func quitFromMenu() {
        store.write(Keeper.Quit(reason: .menu, session: session, at: Date()), quitNote)
        NSApp.terminate(nil)
    }

    // MARK: Signals

    /// A signal to stop says which process sent it. Write it down, then quit properly: the keeper
    /// brings Sourdine back, and Sourdine tells you who it was.
    private static func watchSignals() {
        var ends: [Int32] = [0, 0]
        guard signals == nil, pipe(&ends) == 0 else { return }
        sourdine_signals_watch(ends[1])
        let source = DispatchSource.makeReadSource(fileDescriptor: ends[0], queue: .main)
        source.setEventHandler {
            var record: [Int32] = [0, 0]
            guard read(ends[0], &record, 8) == 8 else { return }
            let sender = pid_t(record[1])
            let program = sender > 0 ? Who.program(sender) : nil
            let stop = Keeper.Stop(at: Date(), by: program?.identity.name ?? (sender > 0 ? "process \(sender)" : nil),
                                   byPath: program.map(\.executable), signal: record[0], forced: false)
            MainActor.assumeIsolated {
                store.write(stop, stopNote)
                NSApp.terminate(nil)
            }
        }
        source.resume()
        signals = source
    }

    // MARK: Login item

    static var isOn: Bool { agent.status == .enabled }
    static var needsApproval: Bool { agent.status == .requiresApproval }

    static func setOn(_ on: Bool) throws {
        if on { try agent.register() } else { try agent.unregister() }
    }

    /// 0.1.0 opened at login on its own. From 0.2.0 the keeper does it, and brings Sourdine back if it stops.
    static func takeOverTheLoginItem() {
        guard SMAppService.mainApp.status == .enabled else { return }
        try? SMAppService.mainApp.unregister()
        try? agent.register()
    }
}
