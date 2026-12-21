import Foundation

/// What one app may hear.
public enum Choice: String, Codable, CaseIterable, Sendable {
    /// Your voice.
    case allow
    /// Silence.
    case mute
    /// A murmur made from nothing.
    case jam
}

/// What the signature of a running program says about it.
public enum Trust: Codable, Hashable, Sendable {
    /// Part of macOS.
    case apple
    /// Signed by a developer Apple knows, with the name on the certificate.
    case developer(String)
    /// Signed by nobody in particular: anyone could have made it.
    case anonymous
    /// Not signed, or changed since it was signed.
    case broken

    /// A choice is remembered only when the signature proves it is the same app next time.
    public var canBeRemembered: Bool {
        switch self {
        case .apple, .developer: true
        case .anonymous, .broken: false
        }
    }
}

/// Who is listening. The signature makes the identity, not the name: a fake "Zoom" is not Zoom.
public struct Identity: Codable, Hashable, Sendable {
    public var key: String
    public var name: String
    public var trust: Trust
    /// The .app, or the program itself when there is no app around it.
    public var path: String

    public init(key: String, name: String, trust: Trust, path: String) {
        self.key = key
        self.name = name
        self.trust = trust
        self.path = path
    }

    /// - Parameters:
    ///   - identifier: the bundle identifier, or the signing identifier of a program without a bundle.
    ///   - team: the developer's team, from the signature of the running code.
    ///   - fingerprint: the hash of the running code.
    public static func key(identifier: String, team: String?, trust: Trust, path: String, fingerprint: String) -> String {
        switch trust {
        case .apple: "apple/\(identifier)"
        case .developer: "team/\(team ?? "?")/\(identifier)"
        case .anonymous, .broken: "file/\(path)#\(fingerprint)"
        }
    }

    public var isApp: Bool { path.hasSuffix(".app") }
}

/// Where a program lives.
public enum Paths {
    /// "/Applications/Brave Browser.app" for any of Brave's helpers, nil for a program without an app around it.
    public static func enclosingApp(of executable: String) -> String? {
        var kept: [Substring] = []
        for part in executable.split(separator: "/", omittingEmptySubsequences: true) {
            kept.append(part)
            if part.lowercased().hasSuffix(".app") { return "/" + kept.joined(separator: "/") }
        }
        return nil
    }
}

/// Parts of macOS that listen because you talk to macOS itself: Siri, dictation, FaceTime, the level
/// meter in System Settings. They are listed like every other app, but don't raise an alert.
/// Everything else signed by Apple asks once: QuickTime Player, Voice Memos or a command like
/// `screencapture` can be driven by another program.
public enum SystemListeners {
    static let identifiers: Set<String> = [
        "com.apple.CoreSpeech", "com.apple.corespeechd", "com.apple.assistantd", "com.apple.Siri", "com.apple.siri.launcher",
        "com.apple.inputmethod.ironwood", "com.apple.SpeechRecognitionCore.speechrecognitiond", "com.apple.speech.speechsynthesisd",
        "com.apple.avconferenced", "com.apple.FaceTime", "com.apple.systempreferences", "com.apple.Sound-Settings.extension",
        "com.apple.controlcenter", "com.apple.accessibility.voicecontrol", "com.apple.SpeechRecognitionServer",
    ]

    public static func includes(_ identity: Identity) -> Bool {
        guard identity.trust == .apple, identity.key.hasPrefix("apple/") else { return false }
        return identifiers.contains(String(identity.key.dropFirst("apple/".count)))
    }
}
