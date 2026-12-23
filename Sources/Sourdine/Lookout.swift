import AppKit
import CoreMediaIO
import SourdineCore

/// Watches the camera and the screen.
///
/// macOS checks the permission of every app that wants the camera or a picture of the screen, and
/// writes each check to its log with the name and number of the process: that says who. The camera
/// itself says when it is on. Sourdine reads only those log lines, as they happen, and keeps nothing
/// but names and times.
///
/// Everything runs on one serial queue. The interface reads snapshots.
final class Lookout {
    struct Snapshot: Equatable, Sendable {
        var cameraOn = false
        var cameras: [String] = []
        /// Camera users while it is on, and who took pictures of the screen a moment ago.
        var now: [Sighting] = []
        /// Waiting for your choice, oldest first.
        var asks: [Sighting] = []
        var rules: [WatchRule] = []
        var visits: [Visit] = []
        /// The log can't be read: Sourdine sees the camera turn on, not who did it.
        var blind: String?
        var choicesWereChanged = false
    }

    var onChange: @MainActor (Snapshot) -> Void = { _ in }

    private let queue = DispatchQueue(label: "dev.sidali.sourdine.lookout", qos: .userInitiated)
    /// Reading a signature can take a while: never on the queue that reacts to the camera.
    private let detective = DispatchQueue(label: "dev.sidali.sourdine.lookout.who", qos: .userInitiated, attributes: .concurrent)
    private let store: Store
    private var state: Sightings
    private var log = PermissionLog()
    private lazy var tap = PermissionTap(queue: queue)
    private var listWatch: CameraWatch?
    private var deviceWatches: [CameraWatch] = []
    private var exits: [pid_t: DispatchSourceProcess] = [:]
    private var ticker: DispatchSourceTimer?
    private var blind: String?
    private var choicesWereChanged = false
    private var published: Snapshot?
    private var started = false

    /// Reads nothing yet: the files and the Keychain wait for `start`, so that building the interface
    /// (for pictures, for tests) never touches your choices.
    init(store: Store = Store()) {
        self.store = store
        state = Sightings()
    }

    func start() {
        queue.async { [self] in
            guard !started else { return }
            started = true
            var book = WatchBook()
            switch store.loadWatchRules() {
            case .fine(let loaded): book = loaded
            case .changedByAnotherProgram: choicesWereChanged = true
            }
            state = Sightings(book: book, history: store.loadWatchHistory())
            tap.onMessage = { [weak self] in self?.read($0) }
            tap.onProblem = { [weak self] problem in
                self?.blind = problem
                self?.publish()
            }
            tap.start()
            listWatch = CameraWatch(Cameras.system, CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices), on: queue) { [weak self] in
                self?.devicesChanged()
            }
            devicesChanged()
            let ticker = DispatchSource.makeTimerSource(queue: queue)
            ticker.schedule(deadline: .now() + 15, repeating: 15)
            ticker.setEventHandler { [weak self] in
                guard let self else { return }
                self.state.tick(at: Date())
                self.publish()
            }
            ticker.resume()
            self.ticker = ticker
            publish()
        }
    }

    func stop() {
        queue.sync {
            tap.stop()
            ticker?.cancel()
            deviceWatches = []
            listWatch = nil
            store.saveWatchHistory(state.history)
        }
    }

    // MARK: Your choices

    func decide(_ sighting: Sighting, _ verdict: Verdict, remember: Bool) {
        queue.async { [self] in
            perform(state.decide(sighting.handle, sensor: sighting.sensor, verdict, remember: remember))
            if verdict == .block { revoke(sighting.identity, sighting.sensor) }
            publish()
        }
    }

    func dismiss(_ sighting: Sighting) {
        queue.async { [self] in
            state.dismiss(sighting.handle, sensor: sighting.sensor, at: Date())
            publish()
        }
    }

    func set(_ rule: WatchRule, _ verdict: Verdict) {
        queue.async { [self] in
            perform(state.setRule(rule.identity, sensor: rule.sensor, verdict))
            if verdict == .block { revoke(rule.identity, rule.sensor) }
            publish()
        }
    }

    func forget(_ rule: WatchRule) {
        queue.async { [self] in
            perform(state.forget(rule.id))
            publish()
        }
    }

    func clearHistory() {
        queue.async { [self] in
            state.clearHistory()
            store.saveWatchHistory(state.history)
            publish()
        }
    }

    func acceptChangedChoices() {
        queue.async { [self] in
            choicesWereChanged = false
            publish()
        }
    }

    // MARK: What macOS says

    private func read(_ message: String) {
        guard let check = log.read(message, at: Date()), check.opensTheCamera || check.takesAPictureOfTheScreen else { return }
        let pid = check.accessing.pid
        detective.async { [weak self] in
            let program = Who.program(pid)
            self?.queue.async { self?.sighted(check, program) }
        }
    }

    private func sighted(_ check: PermissionCheck, _ program: Who.Program?) {
        let identity = program?.identity ?? Self.stranger(check.accessing)
        perform(state.checked(check, identity: identity, openedBy: program?.openedBy))
        watchExit(check.accessing.pid)
        publish()
    }

    /// Gone before Sourdine could read its signature: it has a name, but nothing proves who it is.
    static func stranger(_ process: PermissionCheck.Process) -> Identity {
        let executable = process.path ?? process.identifier
        let app = Paths.enclosingApp(of: executable)
        return Identity(key: "file/\(app ?? executable)#gone-\(process.pid)", name: app.map(Who.displayName) ?? (executable as NSString).lastPathComponent,
                        trust: .broken, path: app ?? executable)
    }

    private func devicesChanged() {
        deviceWatches = Cameras.devices().map { id in
            CameraWatch(id, CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere), on: queue) { [weak self] in self?.camerasChanged() }
        }
        camerasChanged()
    }

    private func camerasChanged() {
        let running = Cameras.devices().filter(Cameras.isRunning).map(Cameras.name)
        perform(state.cameras(running: running, at: Date()))
        for sighting in state.now where sighting.pid > 0 { watchExit(sighting.pid) }
        publish()
    }

    private func watchExit(_ pid: pid_t) {
        guard pid > 0, exits[pid] == nil else { return }
        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: queue)
        source.setEventHandler { [weak self] in self?.exited(pid) }
        exits[pid] = source
        source.resume()
        // Already gone between the check and now.
        if kill(pid, 0) != 0, errno == ESRCH { exited(pid) }
    }

    private func exited(_ pid: pid_t) {
        exits.removeValue(forKey: pid)?.cancel()
        perform(state.ended(pid, at: Date()))
        publish()
    }

    // MARK: Doing it

    private func perform(_ actions: [Sightings.Action]) {
        for action in actions {
            switch action {
            case .stop(let pid, _): Self.stop(pid)
            case .saveRules: store.save(state.book)
            case .saveHistory: store.saveWatchHistory(state.history)
            }
        }
    }

    /// Quit at once: the camera stays on for as long as the app runs.
    static func stop(_ pid: pid_t) {
        guard pid > 1, pid != getpid() else { return }
        if let app = NSRunningApplication(processIdentifier: pid) {
            app.forceTerminate()
        } else {
            kill(pid, SIGKILL)
        }
    }

    /// macOS will ask you again before it gives this app the camera or the screen.
    private func revoke(_ identity: Identity, _ sensor: Sensor) {
        guard let bundle = Self.bundleIdentifier(identity) else { return }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        task.arguments = ["reset", sensor == .camera ? "Camera" : "ScreenCapture", bundle]
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        try? task.run()
    }

    /// The bundle of a signed app. macOS's own permissions are never touched.
    static func bundleIdentifier(_ identity: Identity) -> String? {
        guard identity.key.hasPrefix("team/"), identity.isApp else { return nil }
        let parts = identity.key.split(separator: "/", maxSplits: 2)
        return parts.count == 3 ? String(parts[2]) : nil
    }

    // MARK: For the interface

    private func publish() {
        var s = Snapshot()
        s.cameraOn = state.cameraOn
        s.cameras = state.cameras
        s.now = state.now
        s.asks = state.asks
        s.rules = state.book.sorted
        s.visits = state.history.visits
        s.blind = blind
        s.choicesWereChanged = choicesWereChanged
        guard s != published else { return }
        published = s
        let send = onChange
        DispatchQueue.main.async { MainActor.assumeIsolated { send(s) } }
    }
}

// MARK: - Reading the log

/// The permission checks of macOS, as they happen: `log stream`, filtered to these three lines.
final class PermissionTap {
    static let predicate = #"process == "tccd" AND (eventMessage BEGINSWITH "AUTHREQ_CTX" OR eventMessage BEGINSWITH "AUTHREQ_ATTRIBUTION" OR eventMessage BEGINSWITH "AUTHREQ_RESULT")"#

    var onMessage: (String) -> Void = { _ in }
    var onProblem: (String?) -> Void = { _ in }

    private let queue: DispatchQueue
    private var process: Process?
    private var pending = Data()
    private var errors = Data()
    private var stopped = false
    private var starts: [Date] = []

    init(queue: DispatchQueue) { self.queue = queue }

    func start() {
        stopped = false
        launch()
    }

    func stop() {
        stopped = true
        process?.terminationHandler = nil
        process?.terminate()
        process = nil
    }

    private func launch() {
        guard !stopped else { return }
        starts = starts.filter { Date().timeIntervalSince($0) < 300 } + [Date()]
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/log")
        task.arguments = ["stream", "--style", "ndjson", "--level", "default", "--predicate", Self.predicate]
        let out = Pipe(), err = Pipe()
        task.standardOutput = out
        task.standardError = err
        out.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            self?.queue.async { self?.consume(data) }
        }
        err.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            self?.queue.async { self?.errors.append(data) }
        }
        task.terminationHandler = { [weak self] _ in
            out.fileHandleForReading.readabilityHandler = nil
            err.fileHandleForReading.readabilityHandler = nil
            self?.queue.async { self?.ended() }
        }
        do {
            try task.run()
            process = task
            onProblem(nil)
        } catch {
            onProblem("macOS doesn't let Sourdine read its log (\(error.localizedDescription)).")
        }
    }

    private func consume(_ data: Data) {
        pending.append(data)
        while let newline = pending.firstIndex(of: 0x0A) {
            let line = pending[pending.startIndex..<newline]
            pending.removeSubrange(pending.startIndex...newline)
            guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let message = object["eventMessage"] as? String else { continue }
            onMessage(message)
        }
        if pending.count > 1 << 20 { pending.removeAll() }
    }

    private func ended() {
        process = nil
        guard !stopped else { return }
        let said = String(decoding: errors, as: UTF8.self)
        errors.removeAll()
        if said.localizedCaseInsensitiveContains("admin") {
            onProblem("Reading who uses the camera and the screen needs an administrator account.")
            return
        }
        // It stopped by itself: start again, slower if it keeps stopping.
        let delay: Double = starts.count > 5 ? 60 : 2
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in self?.launch() }
    }
}

// MARK: - Cameras

/// The cameras macOS knows, and whether each one is in use. macOS doesn't say by whom.
enum Cameras {
    static let system = CMIOObjectID(kCMIOObjectSystemObject)

    static func address(_ selector: CMIOObjectPropertySelector) -> CMIOObjectPropertyAddress {
        CMIOObjectPropertyAddress(mSelector: selector, mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                                  mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
    }

    static func devices() -> [CMIOObjectID] {
        var a = address(CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices)), size: UInt32 = 0, used: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(system, &a, 0, nil, &size) == 0, size > 0 else { return [] }
        var ids = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
        guard CMIOObjectGetPropertyData(system, &a, 0, nil, size, &used, &ids) == 0 else { return [] }
        return Array(ids.prefix(Int(used) / MemoryLayout<CMIOObjectID>.size))
    }

    static func isRunning(_ device: CMIOObjectID) -> Bool {
        var a = address(CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere)), value: UInt32 = 0, used: UInt32 = 0
        return CMIOObjectGetPropertyData(device, &a, 0, nil, UInt32(MemoryLayout<UInt32>.size), &used, &value) == 0 && value != 0
    }

    static func name(_ device: CMIOObjectID) -> String {
        var a = address(CMIOObjectPropertySelector(kCMIOObjectPropertyName)), value: Unmanaged<CFString>?, used: UInt32 = 0
        guard CMIOObjectGetPropertyData(device, &a, 0, nil, UInt32(MemoryLayout<Unmanaged<CFString>?>.size), &used, &value) == 0 else { return "Camera" }
        return value?.takeRetainedValue() as String? ?? "Camera"
    }
}

final class CameraWatch {
    private let object: CMIOObjectID
    private var address: CMIOObjectPropertyAddress
    private let queue: DispatchQueue
    private let block: CMIOObjectPropertyListenerBlock

    init(_ object: CMIOObjectID, _ selector: CMIOObjectPropertySelector, on queue: DispatchQueue, _ action: @escaping () -> Void) {
        self.object = object
        address = Cameras.address(selector)
        self.queue = queue
        block = { _, _ in action() }
        CMIOObjectAddPropertyListenerBlock(object, &address, queue, block)
    }

    deinit { CMIOObjectRemovePropertyListenerBlock(object, &address, queue, block) }
}
