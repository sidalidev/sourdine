import AppKit
import AVFoundation
import CoreAudio
import SourdineCore
import SourdineDriver

/// Watches every program that uses sound, and decides what each one hears.
///
/// macOS tells us the moment a program starts listening, a few milliseconds before the microphone
/// runs. Two ways to act on it:
/// - The program listens to the Sourdine microphone (the driver): it gets its own version of the
///   sound, silence until you choose. Nobody else notices anything.
/// - The program goes straight to a real microphone: Sourdine takes that microphone for itself
///   (Core Audio's exclusive mode), and the program receives nothing, not even one sample.
///
/// Everything runs on one serial queue. The interface reads snapshots.
final class Guard {
    struct Microphone: Equatable, Identifiable, Sendable {
        var uid: String
        var name: String
        var id: String { uid }
    }

    enum Hears: Equatable, Sendable { case voice, silence, murmur }

    struct Row: Equatable, Identifiable, Sendable {
        /// What a choice applies to: the app, or this one process when its signature proves nothing.
        var handle: String
        var pid: pid_t
        var identity: Identity
        var executable: String
        var openedBy: String?
        var started: Date?
        var since: Date
        /// nil once it has stopped listening.
        var listening: Bool
        var choice: Choice?
        var hears: Hears
        /// It uses a real microphone directly instead of the Sourdine one.
        var direct: Bool
        /// It is allowed, but goes silent because someone else is being kept out of the same microphone.
        var silencedByAnother: Bool
        /// Its microphone can't be held (a headset that also plays sound): it can only be quit.
        var outOfReach: Bool
        var id: String { "\(handle)@\(pid)" }
    }

    enum Driver: Equatable, Sendable {
        case missing, outdated
        /// Installed, but macOS hasn't given Sourdine the microphone yet.
        case waitingForPermission
        case checking
        /// Installed, but it didn't pass the check: Sourdine goes on without it.
        case broken(String)
        case ready
    }

    struct Snapshot: Equatable, Sendable {
        var driver = Driver.missing
        var guarding = true
        var listeners: [Row] = []
        /// Waiting for your choice, oldest first. A program stays here after it stops listening.
        var asks: [Row] = []
        var rules: [Rule] = []
        var visits: [Visit] = []
        var source: Microphone?
        var sources: [Microphone] = []
        var problem: String?
        var choicesWereChanged = false
    }

    var onChange: @MainActor (Snapshot) -> Void = { _ in }

    let queue = DispatchQueue(label: "dev.sidali.sourdine.guard", qos: .userInteractive)
    private let store: Store
    private let voice = Voice()
    private let me = getpid()

    // MARK: State (on the queue)

    private final class Tracked {
        let pid: pid_t
        var watch: Watch?
        var program: Who.Program?
        init(pid: pid_t) { self.pid = pid }
    }

    private struct Live {
        var through = false
        /// Real microphones it is listening to right now.
        var devices: Set<AudioObjectID> = []
        /// Real microphones it wanted when they were taken away from it.
        var kept: Set<AudioObjectID> = []
        var since = Date()
        var visit: UUID?
        var direct: Set<AudioObjectID> { devices.union(kept) }
    }

    private var tracked: [AudioObjectID: Tracked] = [:]
    private var live: [pid_t: Live] = [:]
    private var asked: [String: Row] = [:]
    /// Choices that only hold until the program quits, by handle.
    private var passing: [String: (choice: Choice, identity: Identity)] = [:]
    private var rules = RuleBook()
    private var history = History()
    private var held: Set<AudioObjectID> = []
    private var driver: DriverLink?
    private var driverState = Driver.missing
    private var guarding: Bool
    private var source = HAL.none
    private var problem: String?
    private var choicesWereChanged = false
    private var systemWatches: [Watch] = []
    private var heartbeat: DispatchSourceTimer?
    private var probe: DispatchSourceTimer?
    private var probing = false
    private var cameBack: Set<pid_t> = []
    /// Reading a signature can take a while: never on the queue that has to react within milliseconds.
    private let detective = DispatchQueue(label: "dev.sidali.sourdine.who", qos: .userInitiated, attributes: .concurrent)
    private var published: Snapshot?
    private var stopped = false
    private var activity: NSObjectProtocol?
    private var check: ChainCheck?
    /// What this process itself may hear, during the check only.
    private var mine: Choice?
    private var allowedToUseMicrophone = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    private var defaultFights: [Date] = []

    private let sourceKey = "microphone", guardingKey = "guarding"

    init(store: Store = Store()) {
        self.store = store
        guarding = UserDefaults.standard.object(forKey: guardingKey) as? Bool ?? true
    }

    // MARK: - Life

    func start() {
        voice.onProblem = { [weak self] text in
            self?.queue.async { self?.problem = text; self?.publish() }
        }
        queue.async { [self] in
            switch store.loadRules() {
            case .fine(let book): rules = book
            case .changedByAnotherProgram: choicesWereChanged = true
            }
            history = store.loadHistory()
            // Without this, macOS slows down apps without a window. Sourdine has to react within milliseconds.
            activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Guarding the microphone")
            connect()

            let beat = DispatchSource.makeTimerSource(queue: queue)
            beat.schedule(deadline: .now() + 3, repeating: 3)
            beat.setEventHandler { [weak self] in self?.beat() }
            beat.resume()
            heartbeat = beat
            let probe = DispatchSource.makeTimerSource(queue: queue)
            probe.schedule(deadline: .now() + 10, repeating: 10)
            probe.setEventHandler { [weak self] in self?.checkWhoStillWantsTheMicrophone() }
            probe.resume()
            self.probe = probe
        }
    }

    /// Gives everything back: the usual microphone, for everyone. Nothing is watched any more.
    func stop() {
        queue.sync {
            stopped = true
            heartbeat?.cancel()
            probe?.cancel()
            systemWatches = []
            giveBackDefaultInput()
            driver?.send(on: false, hears: [:])
            for device in held { release(device) }
            for pid in live.keys { endVisit(pid) }
            tracked = [:]
            live = [:]
            store.save(history)
        }
        voice.stopNow()
    }

    private func connect() {
        guard !stopped else { return }
        systemWatches = [
            Watch(HAL.system, kAudioHardwarePropertyProcessObjectList, on: queue) { [weak self] in self?.processesChanged() },
            Watch(HAL.system, kAudioHardwarePropertyDevices, on: queue) { [weak self] in self?.devicesChanged() },
            Watch(HAL.system, kAudioHardwarePropertyDefaultInputDevice, on: queue) { [weak self] in self?.defaultInputChanged() },
            Watch(HAL.system, kAudioHardwarePropertyServiceRestarted, on: queue) { [weak self] in self?.coreAudioRestarted() },
        ]
        chooseSource()
        findDriver()
        processesChanged()
        evaluate()
    }

    private func coreAudioRestarted() {
        for pid in live.keys { endVisit(pid) }
        tracked = [:]
        held = []
        live = [:]
        check = nil
        mine = nil
        driverState = .missing
        voice.stop()
        // Its devices come back one by one.
        queue.asyncAfter(deadline: .now() + 1) { [weak self] in self?.connect() }
    }

    private func beat() {
        // Silent as long as the microphone isn't used: after a few seconds the driver takes it away.
        guard guarding, let driver, driverState == .ready || driverState == .checking else { return }
        driver.send(on: true, hears: mine.map { [me: $0] } ?? known())
    }

    // MARK: - Your choices

    /// `handle` is an app, or a single process when its signature proves nothing.
    func decide(_ handle: String, _ choice: Choice, remember: Bool) {
        queue.async { [self] in
            guard let identity = tracked.values.first(where: { self.handle($0) == handle })?.program?.identity ?? asked[handle]?.identity else { return }
            passing[handle] = nil
            if !remember || !rules.set(choice, for: identity) {
                if isRunning(handle, identity) { passing[handle] = (choice, identity) }
            }
            asked[handle] = nil
            store.save(rules)
            evaluate()
        }
    }

    func setRule(_ identity: Identity, _ choice: Choice) {
        queue.async { [self] in
            rules.set(choice, for: identity)
            passing[identity.key] = nil
            asked[identity.key] = nil
            store.save(rules)
            evaluate()
        }
    }

    func forget(_ key: String) {
        queue.async { [self] in
            rules.forget(key)
            passing[key] = nil
            store.save(rules)
            evaluate()
        }
    }

    func dismiss(_ handle: String) {
        queue.async { [self] in
            asked[handle] = nil
            evaluate()
        }
    }

    func setGuarding(_ on: Bool) {
        queue.async { [self] in
            guarding = on
            UserDefaults.standard.set(on, forKey: guardingKey)
            if on {
                findDriver()
            } else {
                asked = [:]
                if driverState == .checking { driverState = .missing }
                giveBackDefaultInput()
                driver?.send(on: false, hears: [:])
                voice.stop()
                for device in held { release(device) }
            }
            evaluate()
        }
    }

    func setSource(_ uid: String) {
        queue.async { [self] in
            let device = HAL.device(uid: uid)
            guard device != HAL.none else { return }
            source = device
            UserDefaults.standard.set(uid, forKey: sourceKey)
            evaluate()
        }
    }

    func clearHistory() {
        queue.async { [self] in
            history.clear()
            store.save(history)
            publish()
        }
    }

    func acceptChangedChoices() {
        queue.async { [self] in
            choicesWereChanged = false
            publish()
        }
    }

    /// After installing or removing the driver, or when you gave Sourdine the microphone.
    func driverChanged() {
        queue.async { [self] in
            allowedToUseMicrophone = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
            if case .broken = driverState { driverState = .missing }
            findDriver()
            evaluate()
        }
    }

    // MARK: - What macOS tells us

    private func processesChanged() {
        guard !stopped else { return }
        let now = Set(HAL.processes)
        for object in tracked.keys where !now.contains(object) {
            if let gone = tracked.removeValue(forKey: object) { quit(gone.pid) }
        }
        for object in now where tracked[object] == nil {
            let pid = HAL.pid(object)
            guard pid > 0, pid != me else { continue }
            let new = Tracked(pid: pid)
            tracked[object] = new
            new.watch = Watch(object, kAudioProcessPropertyDevices, kAudioObjectPropertyScopeInput, on: queue) { [weak self] in
                self?.inputsChanged(object)
            }
            // Programs show up here a little before they open the microphone: enough to know who it is.
            identify(new)
            if !HAL.inputs(object).isEmpty { inputsChanged(object) }
        }
        evaluate()
    }

    private func identify(_ process: Tracked) {
        let pid = process.pid
        detective.async { [weak self] in
            let program = Who.program(pid) ?? Who.Program(
                pid: pid, identity: Identity(key: "unknown/\(pid)", name: "Unknown program", trust: .broken, path: ""), executable: "")
            self?.queue.async {
                guard let self else { return }
                process.program = program
                if self.live[pid] != nil { self.beginVisit(pid) }
                self.evaluate()
            }
        }
    }

    private func inputsChanged(_ object: AudioObjectID) {
        guard !stopped, let process = tracked[object] else { return }
        let pid = process.pid
        let inputs = HAL.inputs(object)
        let microphone = driver?.microphone ?? HAL.none
        let through = microphone != HAL.none && inputs.contains(microphone)
        let direct = Set(inputs.filter { $0 != microphone && HAL.isRealMicrophone($0) })

        if through || !direct.isEmpty {
            // Nothing decided for this one: take the microphone first, find out who it is after.
            if guarding, !direct.isEmpty, choice(for: process) != .allow { hold(direct) }
            var entry = live[pid] ?? Live()
            entry.through = through
            entry.kept = entry.kept.subtracting(direct)
            entry.devices = direct
            if probing, !direct.isEmpty { cameBack.insert(pid) }
            live[pid] = entry
            beginVisit(pid)
        } else if var entry = live[pid] {
            // It stopped, or Core Audio stopped it because the microphone was taken away.
            let taken = entry.devices.intersection(held)
            entry.through = false
            entry.kept.formUnion(taken)
            entry.devices = []
            if entry.kept.isEmpty {
                live[pid] = nil
                endVisit(pid)
            } else {
                live[pid] = entry
            }
        }
        evaluate()
    }

    private func quit(_ pid: pid_t) {
        endVisit(pid)
        live[pid] = nil
        for (handle, item) in passing where !isRunning(handle, item.identity) { passing[handle] = nil }
    }

    /// A browser listens through helpers that come and go: the choice lasts as long as the app itself.
    private func isRunning(_ handle: String, _ identity: Identity) -> Bool {
        if tracked.values.contains(where: { self.handle($0) == handle }) { return true }
        guard identity.trust.canBeRemembered, identity.isApp else { return false }
        return NSWorkspace.shared.runningApplications.contains { $0.bundleURL?.path == identity.path }
    }

    private func handle(_ process: Tracked) -> String? {
        guard let identity = process.program?.identity else { return nil }
        return identity.trust.canBeRemembered ? identity.key : "\(identity.key)@\(process.pid)"
    }

    private func devicesChanged() {
        chooseSource()
        findDriver()
        let present = Set(HAL.objects(HAL.system, kAudioHardwarePropertyDevices))
        held.formIntersection(present)
        for pid in live.keys { live[pid]?.kept.formIntersection(present) }
        for (pid, entry) in live where !entry.through && entry.direct.isEmpty {
            live[pid] = nil
            endVisit(pid)
        }
        evaluate()
    }

    /// A program kept out of a real microphone no longer shows whether it still wants it. Give the
    /// microphone back for an instant while it sleeps, and see who reaches for it: it takes the
    /// microphone longer to wake up than it takes Sourdine to hold it again, so nothing is heard.
    private func checkWhoStillWantsTheMicrophone() {
        guard guarding, !probing, live.values.contains(where: { !$0.kept.isEmpty }) else { return }
        guard !live.values.contains(where: { !$0.devices.isEmpty }) else { return }
        let devices = held
        guard !devices.contains(where: { HAL.uint32($0, kAudioDevicePropertyDeviceIsRunningSomewhere) == 1 }) else { return }
        probing = true
        cameBack = []
        for device in devices { release(device) }
        queue.asyncAfter(deadline: .now() + 0.4) { [self] in
            probing = false
            for (pid, entry) in live where !entry.kept.isEmpty && !cameBack.contains(pid) {
                live[pid]?.kept = []
                if !entry.through && entry.devices.isEmpty {
                    live[pid] = nil
                    endVisit(pid)
                }
            }
            evaluate()
        }
        // Whoever comes back is noticed by inputsChanged, which holds the microphone again.
    }

    // MARK: - Acting on it

    private func choice(for process: Tracked) -> Choice? {
        guard let identity = process.program?.identity, let handle = handle(process) else { return nil }
        if let passing = passing[handle] { return passing.choice }
        return rules[identity.key] ?? (SystemListeners.includes(identity) ? .allow : nil)
    }

    private func choice(_ pid: pid_t) -> Choice? {
        tracked.values.first { $0.pid == pid }.flatMap(choice(for:))
    }

    /// What every running program may hear, including those not listening yet, so that an allowed
    /// app is heard from its very first word.
    private func known() -> [pid_t: Choice] {
        var known: [pid_t: Choice] = [:]
        for process in tracked.values {
            if let choice = choice(for: process) { known[process.pid] = choice }
        }
        return known
    }

    private func evaluate() {
        guard !stopped else { return }
        let listeners = live.map { Listener(pid: $0.key, throughSourdine: $0.value.through, direct: !$0.value.direct.isEmpty) }
        let plan = Plan.make(listeners) { choice($0) }

        if guarding, !probing {
            beat()
            // Which microphones to keep: the ones refused programs reach for, and yours during a call.
            var wanted: Set<AudioObjectID> = []
            if plan.holdsMicrophone {
                for (pid, entry) in live where choice(pid) != .allow { wanted.formUnion(entry.direct) }
                if plan.carriesVoice { wanted.insert(source) }
            }
            wanted = wanted.filter(canHold)
            for device in held.subtracting(wanted) { release(device) }
            for device in wanted.subtracting(held) { hold([device]) }

            if plan.carriesVoice, let driver { voice.carry(from: source, to: driver.feed) } else { voice.stop() }

            for pid in plan.undecided {
                if let row = row(pid, plan), asked[row.handle] == nil, asked.count < 20 { asked[row.handle] = row }
            }
            asked = asked.filter { handle, ask in passing[handle] == nil && rules[ask.identity.key] == nil }
        }
        for (pid, entry) in live {
            guard let visit = entry.visit, let row = row(pid, plan) else { continue }
            // What it really heard, not only what you asked for.
            let heard: Choice? = row.hears == .voice ? .allow : row.hears == .murmur ? .jam : row.choice == nil ? nil : .mute
            history.update(visit, choice: heard)
        }
        publish(plan)
    }

    // MARK: The real microphones

    /// A headset that also plays sound can't be held: it would go silent for everyone.
    private func canHold(_ device: AudioObjectID) -> Bool { !HAL.hasStreams(device, kAudioObjectPropertyScopeOutput) }

    private func holder(_ device: AudioObjectID) -> pid_t { pid_t(bitPattern: HAL.uint32(device, kAudioDevicePropertyHogMode) ?? UInt32(bitPattern: -1)) }

    private func hold(_ devices: Set<AudioObjectID>) {
        for device in devices where canHold(device) {
            // Already ours: a newcomer still got in. Letting go and taking it back stops everyone else.
            if holder(device) == me { HAL.set(device, kAudioDevicePropertyHogMode, me) }
            HAL.set(device, kAudioDevicePropertyHogMode, me)
            if holder(device) == me { held.insert(device) } else { held.remove(device) }
        }
    }

    private func release(_ device: AudioObjectID) {
        if holder(device) == me { HAL.set(device, kAudioDevicePropertyHogMode, me) }
        held.remove(device)
    }

    // MARK: The usual microphone of the Mac

    private var realMicrophones: [AudioObjectID] { HAL.objects(HAL.system, kAudioHardwarePropertyDevices).filter(HAL.isRealMicrophone) }

    /// A virtual microphone you picked yourself, like a noise canceller: a fine place to take your voice from.
    private func isOtherMicrophone(_ device: AudioObjectID) -> Bool {
        device != HAL.none && device != driver?.microphone && HAL.hasStreams(device, kAudioObjectPropertyScopeInput)
    }

    private func chooseSource() {
        let real = realMicrophones
        if real.contains(source) || isOtherMicrophone(source) { return }
        let saved = UserDefaults.standard.string(forKey: sourceKey).map(HAL.device(uid:)) ?? HAL.none
        let current = HAL.defaultInput
        source = real.contains(current) ? current
            : real.contains(saved) ? saved
            : real.first { HAL.uint32($0, kAudioDevicePropertyTransportType) == kAudioDeviceTransportTypeBuiltIn } ?? real.first ?? HAL.none
    }

    private func findDriver() {
        driver = DriverLink()
        guard let driver else {
            driverState = .missing
            return
        }
        switch driverState {
        case .checking, .broken: return
        case .ready:
            beat()
            becomeDefaultInput(tries: 10)
        case .missing, .outdated, .waitingForPermission:
            guard driver.version == Int(SOURDINE_DRIVER_VERSION) else {
                driverState = .outdated
                return
            }
            guard allowedToUseMicrophone else {
                driverState = .waitingForPermission
                return
            }
            guard guarding else { return }
            driverState = .checking
            check = ChainCheck(driver, on: queue) { [weak self] choice in
                self?.mine = choice
                self?.beat()
            } done: { [weak self] problem in
                guard let self else { return }
                self.mine = nil
                self.check = nil
                guard self.driverState == .checking else { return }
                if let problem {
                    self.driverState = .broken(problem)
                    driver.send(on: false, hears: [:])
                } else {
                    self.driverState = .ready
                    self.beat()
                    self.becomeDefaultInput(tries: 10)
                }
                self.evaluate()
            }
            check?.start()
        }
    }

    private func becomeDefaultInput(tries: Int) {
        guard guarding, driverState == .ready, let microphone = driver?.microphone else { return }
        if microphone == HAL.none {
            if tries > 0 {
                queue.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.becomeDefaultInput(tries: tries - 1) }
            } else if driverState == .ready {
                driverState = .broken("it doesn't answer any more")
                evaluate()
            }
            return
        }
        if HAL.defaultInput != microphone { HAL.set(HAL.system, kAudioHardwarePropertyDefaultInputDevice, microphone) }
    }

    /// AirPods connected, or another microphone picked in System Settings: that is the one you want
    /// to speak into. Apps keep listening to Sourdine.
    private func defaultInputChanged() {
        let chosen = HAL.defaultInput
        guard guarding, driverState == .ready, let microphone = driver?.microphone, microphone != HAL.none, chosen != microphone else {
            chooseSource()
            publish()
            return
        }
        if HAL.isRealMicrophone(chosen) || isOtherMicrophone(chosen) {
            source = chosen
            UserDefaults.standard.set(HAL.uid(chosen), forKey: sourceKey)
        }
        // Another program insisting on its own microphone: don't fight it forever.
        defaultFights = defaultFights.filter { $0.timeIntervalSinceNow > -10 } + [Date()]
        if defaultFights.count > 6 {
            problem = "Another app keeps changing the microphone of this Mac. Choose Sourdine in System Settings > Sound > Input."
        } else {
            queue.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.becomeDefaultInput(tries: 0) }
        }
        evaluate()
    }

    private func giveBackDefaultInput() {
        guard let microphone = driver?.microphone, microphone != HAL.none, HAL.defaultInput == microphone, source != HAL.none else { return }
        HAL.set(HAL.system, kAudioHardwarePropertyDefaultInputDevice, source)
    }

    // MARK: - History

    private func beginVisit(_ pid: pid_t) {
        guard live[pid]?.visit == nil, let program = tracked.values.first(where: { $0.pid == pid })?.program else { return }
        let now = Date()
        if let again = history.reopen(key: program.identity.key, now: now) {
            live[pid]?.visit = again
        } else {
            let visit = Visit(name: program.identity.name, key: program.identity.key, path: program.identity.path, start: now, choice: choice(pid))
            history.open(visit)
            live[pid]?.visit = visit.id
        }
        store.save(history)
    }

    private func endVisit(_ pid: pid_t) {
        guard let visit = live[pid]?.visit else { return }
        history.close(visit, at: Date())
        live[pid]?.visit = nil
        store.save(history)
    }

    // MARK: - For the interface

    private func row(_ pid: pid_t, _ plan: Plan) -> Row? {
        guard let process = tracked.values.first(where: { $0.pid == pid }), let program = process.program, let handle = handle(process) else { return nil }
        let entry = live[pid]
        let choice = choice(pid)
        let silenced = plan.alsoSilenced.contains(pid) && !(entry?.direct.isDisjoint(with: held) ?? true)
        // Still listening to a microphone that isn't ours: a headset, or one another app took for itself.
        let outOfReach = guarding && choice != .allow && !(entry?.devices ?? []).subtracting(held).isEmpty
        let hears: Hears
        if !guarding || outOfReach {
            hears = .voice
        } else if silenced {
            hears = .silence
        } else {
            switch choice {
            case .allow: hears = .voice
            case .jam: hears = entry?.through == true ? .murmur : .silence
            case .mute, nil: hears = .silence
            }
        }
        return Row(handle: handle, pid: pid, identity: program.identity, executable: program.executable, openedBy: program.openedBy, started: program.started,
                   since: entry?.since ?? Date(), listening: entry != nil, choice: choice, hears: hears,
                   direct: !(entry?.direct.isEmpty ?? true), silencedByAnother: silenced, outOfReach: outOfReach)
    }

    private func publish(_ plan: Plan? = nil) {
        let plan = plan ?? Plan.make(live.map { Listener(pid: $0.key, throughSourdine: $0.value.through, direct: !$0.value.direct.isEmpty) }) { choice($0) }
        var s = Snapshot()
        s.driver = driverState
        s.guarding = guarding
        s.listeners = live.keys.compactMap { row($0, plan) }.sorted { ($0.since, $0.pid) < ($1.since, $1.pid) }
        for (handle, ask) in asked {
            var now = s.listeners.first { $0.handle == handle } ?? ask
            now.since = ask.since
            now.listening = s.listeners.contains { $0.handle == handle }
            asked[handle] = now
        }
        s.asks = asked.values.sorted { ($0.since, $0.pid) < ($1.since, $1.pid) }
        s.rules = rules.sorted
        s.visits = history.visits
        s.sources = realMicrophones.map { Microphone(uid: HAL.uid($0), name: HAL.name($0)) }
        s.source = source == HAL.none ? nil : Microphone(uid: HAL.uid(source), name: HAL.name(source))
        if let chosen = s.source, !s.sources.contains(chosen) { s.sources.append(chosen) }
        s.problem = problem
        s.choicesWereChanged = choicesWereChanged
        guard s != published else { return }
        published = s
        let send = onChange
        DispatchQueue.main.async { MainActor.assumeIsolated { send(s) } }
    }
}
