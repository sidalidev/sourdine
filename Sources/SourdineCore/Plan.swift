import Foundation

/// One program using a microphone right now, or stopped by Sourdine while it was trying to.
public struct Listener: Equatable, Sendable {
    public var pid: Int32
    /// It listens to the Sourdine microphone: it can be cut or jammed on its own.
    public var throughSourdine: Bool
    /// It listens to a real microphone, around Sourdine.
    public var direct: Bool

    public init(pid: Int32, throughSourdine: Bool, direct: Bool) {
        self.pid = pid
        self.throughSourdine = throughSourdine
        self.direct = direct
    }
}

/// What to do about everyone listening. Pure logic: no audio here, so every case can be tested.
public struct Plan: Equatable, Sendable {
    /// What each app hears on the Sourdine microphone.
    public var hears: [Int32: Choice] = [:]
    /// Someone allowed is listening: the voice has to be carried from the real microphone.
    public var carriesVoice = false
    /// Keep the real microphone to ourselves, so nobody can listen to it directly.
    public var holdsMicrophone = false
    /// Listening, and you haven't said what to do yet. They hear nothing in the meantime.
    public var undecided: [Int32] = []
    /// Allowed apps that listen to the real microphone directly, and go silent because it is held.
    public var alsoSilenced: [Int32] = []

    public init() {}

    public static func make(_ listeners: [Listener], choice: (Int32) -> Choice?) -> Plan {
        var plan = Plan()
        var directAllowed: [Int32] = []
        var directRefused = false
        for l in listeners.sorted(by: { $0.pid < $1.pid }) {
            let c = choice(l.pid)
            if c == nil { plan.undecided.append(l.pid) }
            if l.throughSourdine {
                plan.hears[l.pid] = c ?? .mute
                if c == .allow { plan.carriesVoice = true }
            }
            if l.direct {
                if c == .allow { directAllowed.append(l.pid) } else { directRefused = true }
            }
        }
        // While the voice is being carried, the microphone is running: hold it in advance, so that
        // someone starting to listen directly gets nothing at all, not even a few milliseconds.
        plan.holdsMicrophone = directRefused || (plan.carriesVoice && directAllowed.isEmpty)
        if plan.holdsMicrophone { plan.alsoSilenced = directAllowed }
        return plan
    }
}
