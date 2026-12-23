import Foundation

/// What Sourdine keeps an eye on.
public enum Sensor: String, Codable, CaseIterable, Sendable {
    case microphone, camera, screen
}

/// What an app may do with the camera or the screen. Sourdine can't hand an app a fake picture the way
/// it hands out silence: it lets the app be, or it stops the app.
public enum Verdict: String, Codable, CaseIterable, Sendable {
    case allow
    /// Quit it now, and every time it tries again.
    case block
}

/// One permission check macOS made: this process wants the camera, or a picture of the screen.
/// macOS writes each check to its log (`tccd`), with the name and number of the process.
public struct PermissionCheck: Equatable, Sendable {
    public struct Process: Equatable, Sendable {
        public var identifier: String
        public var pid: Int32
        public var path: String?
    }

    public var sensor: Sensor
    /// The process that wants it.
    public var accessing: Process
    /// The part of macOS that asked on its behalf (replayd for screen pictures, the camera service...).
    public var requesting: Process
    public var preflight: Bool
    public var allowed: Bool
    public var time: Date
}

/// Puts back together the three lines macOS writes for each permission check.
///
///     AUTHREQ_CTX: msgID=812.7, function=TCCAccessRequest, service=kTCCServiceScreenCapture, preflight=no, ...
///     AUTHREQ_ATTRIBUTION: msgID=812.7, attribution={accessing={TCCDProcess: identifier=..., pid=..., ...}, requesting={...}, },
///     AUTHREQ_RESULT: msgID=812.7, authValue=2, authReason=4, ...
public struct PermissionLog: Sendable {
    private struct Pending {
        var sensor: Sensor?
        var preflight = false
        var accessing: PermissionCheck.Process?
        var requesting: PermissionCheck.Process?
        var seen: Date
    }

    private var pending: [String: Pending] = [:]

    public init() {}

    static let services: [String: Sensor] = [
        "kTCCServiceCamera": .camera, "kTCCServiceScreenCapture": .screen, "kTCCServiceMicrophone": .microphone,
    ]

    /// Feed every line, in order. A complete check comes out with its result line.
    public mutating func read(_ message: String, at time: Date) -> PermissionCheck? {
        guard let id = Self.field("msgID=", in: message, until: ",") else { return nil }
        if message.hasPrefix("AUTHREQ_CTX:") {
            prune(time)
            let service = Self.field("service=", in: message, until: ",") ?? ""
            guard let sensor = Self.services[service] else { pending[id] = nil; return nil }
            pending[id] = Pending(sensor: sensor, preflight: Self.field("preflight=", in: message, until: ",") == "yes", seen: time)
        } else if message.hasPrefix("AUTHREQ_ATTRIBUTION:") {
            guard pending[id] != nil else { return nil }
            pending[id]?.accessing = Self.process("accessing", in: message)
            pending[id]?.requesting = Self.process("requesting", in: message)
        } else if message.hasPrefix("AUTHREQ_RESULT:") {
            guard let done = pending.removeValue(forKey: id), let sensor = done.sensor, let requesting = done.requesting else { return nil }
            let value = Self.field("authValue=", in: message, until: ",")
            return PermissionCheck(sensor: sensor, accessing: done.accessing ?? requesting, requesting: requesting,
                                   preflight: done.preflight, allowed: value == "2", time: time)
        }
        return nil
    }

    /// Checks that never got their result line.
    private mutating func prune(_ now: Date) {
        guard pending.count > 64 else { return }
        pending = pending.filter { now.timeIntervalSince($0.value.seen) < 10 }
    }

    static func field(_ name: String, in text: String, until end: String) -> String? {
        guard let start = text.range(of: name) else { return nil }
        let rest = text[start.upperBound...]
        let value = rest.range(of: end).map { rest[..<$0.lowerBound] } ?? rest
        return value.trimmingCharacters(in: .whitespaces)
    }

    /// `accessing={TCCDProcess: identifier=com.example.app, pid=812, auid=501, euid=501, binary_path=/Applications/...}`
    static func process(_ role: String, in text: String) -> PermissionCheck.Process? {
        guard let start = text.range(of: "\(role)={TCCDProcess: ") else { return nil }
        let rest = text[start.upperBound...]
        guard let close = rest.firstIndex(of: "}") else { return nil }
        let body = String(rest[..<close])
        guard let identifier = field("identifier=", in: body, until: ", pid="),
              let pid = field("pid=", in: body, until: ",").flatMap({ Int32($0) }) else { return nil }
        // The path comes last and may hold commas.
        let path = body.range(of: "binary_path=").map { String(body[$0.upperBound...]) }
        return PermissionCheck.Process(identifier: identifier, pid: pid, path: path?.isEmpty == false ? path : nil)
    }
}

extension PermissionCheck {
    /// The checks that mean a picture of the screen is really being taken, not just a question asked.
    /// replayd serves ScreenCaptureKit, WindowServer the older ways; an app asking for itself is only asking.
    public var takesAPictureOfTheScreen: Bool {
        sensor == .screen && allowed && ["com.apple.replayd", "com.apple.WindowServer"].contains(requesting.identifier)
            && accessing.pid != requesting.pid
    }

    /// A program getting ready to use the camera: apps ask right before they turn it on (Photo Booth
    /// asks only for itself, a second before). It counts once a camera really turns on.
    public var opensTheCamera: Bool { sensor == .camera && allowed }
}

/// Parts of macOS that look at the screen or the camera for you: your own screenshots, the Dock,
/// Control Center. They don't raise an alert. Screen Sharing and everything else does.
public enum SystemWatchers {
    static let identifiers: Set<String> = [
        "com.apple.screencaptureui", "com.apple.screenshot.launcher", "com.apple.Screenshot", "com.apple.dock",
        "com.apple.WindowManager", "com.apple.controlcenter", "com.apple.notificationcenterui", "com.apple.systemuiserver",
        "com.apple.loginwindow", "com.apple.wallpaper.agent", "com.apple.CoreSpeech", "com.apple.accessibility.AXVisualSupportAgent",
        "com.apple.cmio.registerassistantservice", "com.apple.cameracaptured", "com.apple.appleh13camerad",
    ]

    public static func includes(_ identifier: String) -> Bool { identifiers.contains(identifier) }
}
