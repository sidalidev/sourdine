import AppKit
import Darwin
import SourdineCore

// The keeper: starts Sourdine with your session, and starts it again when something stops it.
// It lives inside Sourdine.app (Contents/MacOS/SourdineKeeper) and runs as a launch agent; macOS
// starts the keeper again too if it is stopped. It reads one note: "you quit Sourdine from its menu".

/// .../Sourdine.app/Contents/MacOS/SourdineKeeper: the app is three levels up.
let app: URL = {
    var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
    let me = proc_pidpath(getpid(), &buffer, UInt32(buffer.count)) > 0 ? String(cString: buffer) : CommandLine.arguments[0]
    return URL(fileURLWithPath: me).resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
}()
let notes = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Sourdine")

func session() -> Int32 {
    var info = auditinfo_addr()
    return getaudit_addr(&info, Int32(MemoryLayout<auditinfo_addr>.size)) == 0 ? info.ai_asid : 0
}

func quitNote() -> Keeper.Quit? {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return (try? Data(contentsOf: notes.appendingPathComponent("quit.json"))).flatMap { try? decoder.decode(Keeper.Quit.self, from: $0) }
}

func runningSourdine() -> NSRunningApplication? {
    NSRunningApplication.runningApplications(withBundleIdentifier: Keeper.bundleIdentifier).first { !$0.isTerminated }
}

/// An installer may be halfway through replacing the app.
func intact() -> Bool {
    Bundle(url: app)?.bundleIdentifier == Keeper.bundleIdentifier
        && FileManager.default.isExecutableFile(atPath: app.appendingPathComponent("Contents/MacOS/Sourdine").path)
}

var starts: [Date] = []
var watched: DispatchSourceProcess?
var retry: DispatchWorkItem?

func later(_ seconds: TimeInterval) {
    retry?.cancel()
    let work = DispatchWorkItem { startIfNeeded() }
    retry = work
    DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
}

/// Watch the running app: its end is the moment to look again.
func watch(_ running: NSRunningApplication) {
    let pid = running.processIdentifier
    guard pid > 0 else { return }
    watched?.cancel()
    let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
    source.setEventHandler { later(2) }
    source.resume()
    watched = source
}

func startIfNeeded() {
    if let running = runningSourdine() { return watch(running) }
    guard Keeper.shouldStart(after: quitNote(), session: session(), now: Date()) else { return }
    // Sourdine was removed: nothing left to keep.
    guard FileManager.default.fileExists(atPath: app.path) else { exit(0) }
    guard intact() else { return later(5) }
    let pause = Keeper.pause(after: starts, now: Date())
    if pause > 0 { return later(pause) }
    starts = starts.filter { Date().timeIntervalSince($0) < 60 } + [Date()]
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.activates = false
    configuration.addsToRecentItems = false
    NSWorkspace.shared.openApplication(at: app, configuration: configuration) { running, _ in
        DispatchQueue.main.async {
            if let running { watch(running) } else { later(10) }
        }
    }
}

NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { note in
    guard (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier == Keeper.bundleIdentifier else { return }
    later(2)
}
// In case a notice gets lost.
Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in startIfNeeded() }
DispatchQueue.main.async { startIfNeeded() }
RunLoop.main.run()
