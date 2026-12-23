import CryptoKit
import Foundation

/// An app seen using the camera, or taking pictures of the screen.
public struct Sighting: Equatable, Identifiable, Sendable {
    /// What a choice applies to: the app, or this one process when its signature proves nothing.
    public var handle: String
    public var pid: Int32
    public var sensor: Sensor
    public var identity: Identity
    public var openedBy: String?
    public var since: Date
    public var last: Date
    /// The camera is still on for it, or it took a picture of the screen a moment ago.
    public var active: Bool
    public var verdict: Verdict?
    /// You had blocked it, it tried again, and Sourdine stopped it.
    public var stopped = false
    /// The camera came on without a fresh permission check: Sourdine's best guess at who did it.
    public var guessed = false
    public var id: String { "\(sensor.rawValue)/\(handle)/\(pid)" }

    public init(handle: String, pid: Int32, sensor: Sensor, identity: Identity, openedBy: String?, since: Date, last: Date,
                active: Bool, verdict: Verdict?, stopped: Bool = false, guessed: Bool = false) {
        self.handle = handle
        self.pid = pid
        self.sensor = sensor
        self.identity = identity
        self.openedBy = openedBy
        self.since = since
        self.last = last
        self.active = active
        self.verdict = verdict
        self.stopped = stopped
        self.guessed = guessed
    }

    /// Someone turned the camera on and macOS didn't say who.
    public var unknown: Bool { identity.key == Sightings.unknownKey }
}

public struct WatchRule: Codable, Equatable, Identifiable, Sendable {
    public var identity: Identity
    public var sensor: Sensor
    public var verdict: Verdict
    public var decided: Date
    public var id: String { "\(sensor.rawValue)/\(identity.key)" }

    public init(identity: Identity, sensor: Sensor, verdict: Verdict, decided: Date) {
        self.identity = identity
        self.sensor = sensor
        self.verdict = verdict
        self.decided = decided
    }
}

/// Your choices for the camera and the screen, sealed like the ones for the microphone.
public struct WatchBook: Sendable {
    public private(set) var rules: [String: WatchRule] = [:]

    public init() {}

    public subscript(sensor: Sensor, key: String) -> Verdict? { rules["\(sensor.rawValue)/\(key)"]?.verdict }

    public var sorted: [WatchRule] {
        rules.values.sorted { ($0.identity.name.lowercased(), $0.sensor.rawValue) < ($1.identity.name.lowercased(), $1.sensor.rawValue) }
    }

    @discardableResult
    public mutating func set(_ verdict: Verdict, for identity: Identity, sensor: Sensor, at date: Date = Date()) -> Bool {
        guard identity.trust.canBeRemembered else { return false }
        let rule = WatchRule(identity: identity, sensor: sensor, verdict: verdict, decided: date)
        rules[rule.id] = rule
        return true
    }

    public mutating func forget(_ id: String) { rules[id] = nil }

    public func sealed(with key: SymmetricKey) throws -> Data { try Seal.close(sorted, with: key) }

    public init(sealed data: Data, with key: SymmetricKey) throws {
        for rule in try Seal.open([WatchRule].self, from: data, with: key) where rule.identity.trust.canBeRemembered {
            rules[rule.id] = rule
        }
    }
}

/// Who uses the camera and who takes pictures of the screen, and what to do about it. Pure logic:
/// the app feeds it what macOS says, and carries out the actions it returns.
public struct Sightings: Sendable {
    public enum Action: Equatable, Sendable {
        /// Quit this process: you blocked it.
        case stop(pid: Int32, name: String)
        case saveRules
        case saveHistory
    }

    public static let unknownKey = "unknown"
    /// How long a picture of the screen keeps an app in the list of who is looking.
    public static let screenWindow: TimeInterval = 120
    /// How long a camera check may come before the camera actually turns on.
    public static let cameraWindow: TimeInterval = 15

    public private(set) var book: WatchBook
    public private(set) var history: History
    public private(set) var cameraOn = false
    public private(set) var cameras: [String] = []
    /// Camera users while it is on, and recent pictures of the screen, by id.
    public private(set) var seen: [String: Sighting] = [:]
    /// Waiting for your choice, by sensor and handle.
    public private(set) var asked: [String: Sighting] = [:]
    /// Choices that only hold until the process quits, by sensor and handle.
    private var passing: [String: (verdict: Verdict, pid: Int32)] = [:]
    /// Who got ready to use the camera lately.
    private var ready: [Int32: (identity: Identity, openedBy: String?, time: Date)] = [:]
    private var visits: [String: UUID] = [:]
    /// "Decide later": no new alert for this app and sensor for a while, it keeps being listed.
    private var later: [String: Date] = [:]
    public static let laterFor: TimeInterval = 3600

    public init(book: WatchBook = WatchBook(), history: History = History()) {
        self.book = book
        self.history = history
    }

    public var now: [Sighting] { seen.values.sorted { ($0.since, $0.pid) < ($1.since, $1.pid) } }
    public var asks: [Sighting] { asked.values.sorted { ($0.since, $0.pid) < ($1.since, $1.pid) } }

    public static func handle(_ identity: Identity, pid: Int32) -> String {
        identity.trust.canBeRemembered ? identity.key : "\(identity.key)@\(pid)"
    }

    private static func slot(_ sensor: Sensor, _ handle: String) -> String { "\(sensor.rawValue)/\(handle)" }

    // MARK: What macOS says

    /// A permission check, with who the process really is (its signature, the app around it).
    public mutating func checked(_ check: PermissionCheck, identity: Identity, openedBy: String?) -> [Action] {
        if SystemWatchers.includes(check.accessing.identifier) || SystemWatchers.includes(Self.identifier(identity)) { return [] }
        switch check.sensor {
        case .camera where check.opensTheCamera:
            ready[check.accessing.pid] = (identity, openedBy, check.time)
            ready = ready.filter { check.time.timeIntervalSince($0.value.time) < 1800 }
            guard cameraOn else { return [] }
            dropUnknown()
            return sees(check.accessing.pid, .camera, identity, openedBy, at: check.time, guessed: false)
        case .screen where check.takesAPictureOfTheScreen:
            return sees(check.accessing.pid, .screen, identity, openedBy, at: check.time, guessed: false)
        default:
            return []
        }
    }

    /// A camera turned on or off. `running` lists the cameras in use.
    public mutating func cameras(running: [String], at time: Date) -> [Action] {
        cameras = running
        let on = !running.isEmpty
        guard on != cameraOn else { return [] }
        cameraOn = on
        if !on {
            // The alerts stay: an app that used the camera for two seconds while you were away is worth knowing about.
            for sighting in seen.values where sighting.sensor == .camera { close(sighting, at: time) }
            return [.saveHistory]
        }
        // Who got ready just before: that is who turned it on.
        let fresh = ready.filter { time.timeIntervalSince($0.value.time) < Self.cameraWindow }
        var actions: [Action] = []
        if !fresh.isEmpty {
            for (pid, who) in fresh { actions += sees(pid, .camera, who.identity, who.openedBy, at: time, guessed: false) }
        } else if ready.count == 1, let (pid, who) = ready.first {
            // macOS remembers its answer for a while and doesn't always ask again: the last one that asked.
            actions += sees(pid, .camera, who.identity, who.openedBy, at: time, guessed: true)
        } else {
            let unknown = Identity(key: Self.unknownKey, name: "An app", trust: .broken, path: "")
            actions += sees(0, .camera, unknown, nil, at: time, guessed: true)
        }
        return actions
    }

    /// A process quit.
    public mutating func ended(_ pid: Int32, at time: Date) -> [Action] {
        ready[pid] = nil
        passing = passing.filter { $0.value.pid != pid }
        var changed = false
        for sighting in seen.values where sighting.pid == pid && sighting.sensor == .camera {
            close(sighting, at: time)
            changed = true
        }
        for (slot, ask) in asked where ask.pid == pid { asked[slot]?.active = false }
        return changed ? [.saveHistory] : []
    }

    /// Pictures of the screen fade from the list after a while.
    public mutating func tick(at time: Date) {
        for sighting in seen.values where sighting.sensor == .screen && time.timeIntervalSince(sighting.last) > Self.screenWindow {
            seen[sighting.id] = nil
        }
        for (slot, ask) in asked where ask.sensor == .screen && time.timeIntervalSince(ask.last) > Self.screenWindow {
            asked[slot]?.active = false
        }
    }

    // MARK: Your choices

    public mutating func decide(_ handle: String, sensor: Sensor, _ verdict: Verdict, remember: Bool, at time: Date = Date()) -> [Action] {
        let slot = Self.slot(sensor, handle)
        guard let sighting = asked[slot] ?? seen.values.first(where: { $0.handle == handle && $0.sensor == sensor }) else { return [] }
        asked[slot] = nil
        guard !sighting.unknown else { return [] }
        var actions: [Action] = []
        if remember, book.set(verdict, for: sighting.identity, sensor: sensor, at: time) {
            actions.append(.saveRules)
        } else {
            passing[slot] = (verdict, sighting.pid)
        }
        actions += apply(verdict, to: handle, sensor: sensor)
        return actions
    }

    public mutating func dismiss(_ handle: String, sensor: Sensor, at time: Date = Date()) {
        let slot = Self.slot(sensor, handle)
        asked[slot] = nil
        later[slot] = time
    }

    public mutating func setRule(_ identity: Identity, sensor: Sensor, _ verdict: Verdict, at time: Date = Date()) -> [Action] {
        guard book.set(verdict, for: identity, sensor: sensor, at: time) else { return [] }
        return [.saveRules] + apply(verdict, to: identity.key, sensor: sensor)
    }

    public mutating func forget(_ id: String) -> [Action] {
        book.forget(id)
        return [.saveRules]
    }

    public mutating func clearHistory() { history.clear() }

    /// After reading the rules file, or after another program broke its seal.
    public mutating func replace(_ book: WatchBook) { self.book = book }

    // MARK: Inside

    private func verdict(_ sensor: Sensor, _ handle: String, _ identity: Identity) -> Verdict? {
        passing[Self.slot(sensor, handle)]?.verdict ?? book[sensor, identity.key]
    }

    private static func identifier(_ identity: Identity) -> String {
        identity.key.hasPrefix("apple/") ? String(identity.key.dropFirst("apple/".count)) : ""
    }

    private mutating func sees(_ pid: Int32, _ sensor: Sensor, _ identity: Identity, _ openedBy: String?, at time: Date, guessed: Bool) -> [Action] {
        let handle = Self.handle(identity, pid: pid)
        let verdict = verdict(sensor, handle, identity)
        let id = "\(sensor.rawValue)/\(handle)/\(pid)"
        var sighting = seen[id] ?? Sighting(handle: handle, pid: pid, sensor: sensor, identity: identity, openedBy: openedBy,
                                            since: time, last: time, active: true, verdict: verdict, guessed: guessed)
        let isNew = seen[id] == nil
        sighting.last = time
        sighting.active = true
        sighting.verdict = verdict
        var actions: [Action] = []
        if verdict == .block, !sighting.unknown {
            sighting.stopped = true
            actions.append(.stop(pid: pid, name: identity.name))
        }
        seen[id] = sighting

        // History: a camera visit lasts while the camera is on, pictures of the screen are grouped.
        if sensor == .camera, isNew {
            let visit = Visit(name: identity.name, key: identity.key, path: identity.path, start: time, choice: nil, sensor: .camera, verdict: verdict)
            if let again = history.reopen(key: identity.key, sensor: .camera, now: time) {
                visits[id] = again
                history.update(again, verdict: verdict)
            } else {
                history.open(visit)
                visits[id] = visit.id
            }
            actions.append(.saveHistory)
        } else if sensor == .screen {
            history.touch(Visit(name: identity.name, key: identity.key, path: identity.path, start: time, choice: nil, sensor: .screen, verdict: verdict))
            if isNew { actions.append(.saveHistory) }
        }

        // Ask, unless you already said. A blocked app that tries again is shown too, so you know.
        let slot = Self.slot(sensor, handle)
        let postponed = later[slot].map { time.timeIntervalSince($0) < Self.laterFor } ?? false
        if verdict == .block || verdict == nil && !postponed {
            if var ask = asked[slot] {
                ask.last = time
                ask.active = true
                ask.stopped = sighting.stopped
                asked[slot] = ask
            } else {
                asked[slot] = sighting
            }
        }
        return actions
    }

    private mutating func apply(_ verdict: Verdict, to handle: String, sensor: Sensor) -> [Action] {
        var actions: [Action] = []
        for (id, var sighting) in seen where sighting.handle == handle && sighting.sensor == sensor {
            sighting.verdict = verdict
            if verdict == .block, sighting.active {
                sighting.stopped = true
                actions.append(.stop(pid: sighting.pid, name: sighting.identity.name))
            }
            seen[id] = sighting
            if let visit = visits[id] { history.update(visit, verdict: verdict) }
        }
        if !actions.isEmpty { actions.append(.saveHistory) }
        return actions
    }

    private mutating func close(_ sighting: Sighting, at time: Date) {
        seen[sighting.id] = nil
        if let visit = visits.removeValue(forKey: sighting.id) { history.close(visit, at: time) }
        if var ask = asked[Self.slot(sighting.sensor, sighting.handle)] {
            ask.active = false
            asked[Self.slot(sighting.sensor, sighting.handle)] = ask
        }
    }

    /// A real name arrived for a camera Sourdine first couldn't name.
    private mutating func dropUnknown() {
        for sighting in seen.values where sighting.unknown {
            seen[sighting.id] = nil
            if let visit = visits.removeValue(forKey: sighting.id) { history.remove(visit) }
        }
        asked = asked.filter { !$0.value.unknown }
    }
}
