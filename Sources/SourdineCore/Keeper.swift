import Foundation

/// Sourdine comes back when something stops it, and tells you. A small helper, the keeper, starts with
/// your session and watches the app; the app leaves notes so both know what happened.
public enum Keeper {
    public static let label = "dev.sidali.sourdine.keeper"
    public static let bundleIdentifier = "dev.sidali.sourdine"

    /// Written when the app starts, refreshed every half minute, removed when it quits normally.
    /// Still there at the next start, in the same session: the app was stopped without quitting.
    public struct Alive: Codable, Equatable, Sendable {
        public var pid: Int32
        public var session: Int32
        public var started: Date
        public var beat: Date

        public init(pid: Int32, session: Int32, started: Date, beat: Date) {
            self.pid = pid
            self.session = session
            self.started = started
            self.beat = beat
        }
    }

    /// You quit Sourdine from its menu, or an installer is replacing it: the keeper doesn't bring it back.
    public struct Quit: Codable, Equatable, Sendable {
        public enum Reason: String, Codable, Sendable { case menu, install }
        public var reason: Reason
        public var session: Int32?
        public var at: Date

        public init(reason: Reason, session: Int32?, at: Date) {
            self.reason = reason
            self.session = session
            self.at = at
        }
    }

    /// Sourdine was stopped by something other than you.
    public struct Stop: Codable, Equatable, Identifiable, Sendable {
        public var id = UUID()
        public var at: Date
        /// The program that sent the signal or asked it to quit, when macOS says.
        public var by: String?
        public var byPath: String?
        public var signal: Int32?
        /// Killed outright, or crashed: nothing could be written down at the time.
        public var forced: Bool

        public init(at: Date, by: String? = nil, byPath: String? = nil, signal: Int32? = nil, forced: Bool) {
            self.at = at
            self.by = by
            self.byPath = byPath
            self.signal = signal
            self.forced = forced
        }
    }

    /// Should the keeper start Sourdine now?
    public static func shouldStart(after quit: Quit?, session: Int32, now: Date) -> Bool {
        guard let quit else { return true }
        switch quit.reason {
        case .install: return now.timeIntervalSince(quit.at) > 120
        // Quit from the menu: not before the next session.
        case .menu: return quit.session != session
        }
    }

    /// Several starts within a minute: Sourdine keeps falling over. Wait before trying again.
    public static func pause(after starts: [Date], now: Date) -> TimeInterval {
        starts.filter { now.timeIntervalSince($0) < 60 }.count >= 3 ? 300 : 0
    }

    /// At start: was the previous run stopped without you?
    public static func stop(previous: Alive?, recorded: Stop?, session: Int32) -> Stop? {
        if let recorded { return recorded }
        // A note from another session: you logged out or restarted, that's not a stop.
        guard let previous, previous.session == session else { return nil }
        return Stop(at: previous.beat, forced: true)
    }
}
