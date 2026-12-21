import Foundation

/// One time an app listened, or tried to.
public struct Visit: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var key: String
    public var path: String
    public var start: Date
    public var end: Date?
    /// What it heard. nil: nothing, because you hadn't chosen yet.
    public var choice: Choice?

    public init(id: UUID = UUID(), name: String, key: String, path: String, start: Date, end: Date? = nil, choice: Choice?) {
        self.id = id
        self.name = name
        self.key = key
        self.path = path
        self.start = start
        self.end = end
        self.choice = choice
    }
}

/// Who listened these last 30 days. Names and times only, never sound, and only on this Mac.
public struct History: Codable, Equatable, Sendable {
    public static let days = 30.0
    public static let limit = 2000
    public private(set) var visits: [Visit] = [] // newest first

    public init() {}

    public mutating func open(_ visit: Visit) {
        visits.insert(visit, at: 0)
        trim(now: visit.start)
    }

    /// Short breaks in the same listening (a call reconnecting) count as one visit.
    public mutating func reopen(key: String, now: Date, within seconds: TimeInterval = 15) -> UUID? {
        guard let i = visits.firstIndex(where: { $0.key == key }), let end = visits[i].end, now.timeIntervalSince(end) < seconds else { return nil }
        visits[i].end = nil
        return visits[i].id
    }

    public mutating func close(_ id: UUID, at date: Date) {
        guard let i = visits.firstIndex(where: { $0.id == id }), visits[i].end == nil else { return }
        visits[i].end = date
    }

    public mutating func update(_ id: UUID, choice: Choice?) {
        guard let i = visits.firstIndex(where: { $0.id == id }) else { return }
        visits[i].choice = choice
    }

    /// After a crash, visits left open are closed when they were last known to be going on.
    public mutating func closeAll(at date: Date) {
        for i in visits.indices where visits[i].end == nil { visits[i].end = max(visits[i].start, date) }
    }

    public mutating func trim(now: Date) {
        visits.removeAll { now.timeIntervalSince($0.end ?? $0.start) > Self.days * 86_400 }
        if visits.count > Self.limit { visits.removeLast(visits.count - Self.limit) }
    }

    public mutating func clear() { visits.removeAll { $0.end != nil } }

    /// Last time this app listened.
    public func last(_ key: String) -> Date? { visits.first { $0.key == key }.map { $0.end ?? $0.start } }
}
