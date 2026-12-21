import AppKit
import Darwin
import Security
import SourdineCore

/// Finds out who is behind a process: the app, its signature, who opened it.
enum Who {
    struct Program: Sendable {
        var pid: pid_t
        var identity: Identity
        /// The program that really listens, when it isn't the app itself ("Brave Browser Helper").
        var executable: String
        /// Who started it, when that says something ("Terminal").
        var openedBy: String?
        var started: Date?
    }

    static func program(_ pid: pid_t, depth: Int = 0) -> Program? {
        guard let executable = path(pid) else { return nil }
        let signature = Signature(pid: pid)

        // A service of macOS working for an app (Safari listens through com.apple.WebKit.GPU): name the app.
        if signature.trust == .apple, Paths.enclosingApp(of: executable) == nil, depth < 4,
           let owner = responsible(for: pid), owner != pid, var program = program(owner, depth: depth + 1) {
            program.executable = executable
            program.pid = pid
            return program
        }

        let parent = parent(of: pid)
        let started = started(pid)
        if let app = Paths.enclosingApp(of: executable), let bundle = Bundle(path: app) {
            let identifier = bundle.bundleIdentifier ?? signature.identifier ?? app
            // The signature is the one of the code that runs: a stranger's helper inside "Zoom.app" is not Zoom.
            let identity = Identity(
                key: Identity.key(identifier: identifier, team: signature.team, trust: signature.trust, path: app, fingerprint: signature.fingerprint),
                name: displayName(app), trust: signature.trust, path: app)
            return Program(pid: pid, identity: identity, executable: executable, openedBy: opener(pid, parent: parent, app: app), started: started)
        }
        let name = (executable as NSString).lastPathComponent
        let identity = Identity(
            key: Identity.key(identifier: signature.identifier ?? name, team: signature.team, trust: signature.trust,
                              path: executable, fingerprint: signature.fingerprint),
            name: name, trust: signature.trust, path: executable)
        return Program(pid: pid, identity: identity, executable: executable, openedBy: opener(pid, parent: parent, app: nil), started: started)
    }

    static func displayName(_ app: String) -> String {
        let name = FileManager.default.displayName(atPath: app)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }

    static func path(_ pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        return proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 ? String(cString: buffer) : nil
    }

    private static func info(_ pid: pid_t) -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size ? info : nil
    }

    static func parent(of pid: pid_t) -> pid_t { info(pid).map { pid_t($0.pbi_ppid) } ?? 0 }

    static func started(_ pid: pid_t) -> Date? {
        info(pid).map { Date(timeIntervalSince1970: Double($0.pbi_start_tvsec) + Double($0.pbi_start_tvusec) / 1e6) }
    }

    /// The first app up the chain that isn't the program itself. Programs opened by macOS (launchd) have none.
    private static func opener(_ pid: pid_t, parent: pid_t, app: String?) -> String? {
        if let owner = responsible(for: pid), owner != pid, owner > 1, let path = path(owner) {
            let name = Paths.enclosingApp(of: path)
            if let name, name != app { return displayName(name) }
        }
        var current = parent
        for _ in 0..<12 {
            guard current > 1, let path = path(current) else { return nil }
            if let found = Paths.enclosingApp(of: path), found != app { return displayName(found) }
            current = self.parent(of: current)
        }
        return nil
    }

    /// The app macOS itself holds responsible for a process, the one its permission dialogs name.
    private static let responsibility: (@convention(c) (pid_t) -> pid_t)? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else { return nil }
        return unsafeBitCast(symbol, to: (@convention(c) (pid_t) -> pid_t).self)
    }()

    static func responsible(for pid: pid_t) -> pid_t? {
        guard let owner = responsibility?(pid), owner > 0 else { return nil }
        return owner
    }

    static func icon(_ path: String) -> NSImage { NSWorkspace.shared.icon(forFile: path) }
}

/// The signature of a running program, as macOS checked it.
struct Signature {
    var identifier: String?
    var team: String?
    var fingerprint = ""
    var trust: Trust = .broken

    init(pid: pid_t) {
        var code: SecCode?
        let who = [kSecGuestAttributePid: pid] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, who, [], &code) == errSecSuccess, let code else { return }
        var file: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &file) == errSecSuccess, let file else { return }
        var details: CFDictionary?
        SecCodeCopySigningInformation(file, SecCSFlags(rawValue: kSecCSSigningInformation), &details)
        let info = details as? [CFString: Any] ?? [:]
        identifier = info[kSecCodeInfoIdentifier] as? String
        team = info[kSecCodeInfoTeamIdentifier] as? String
        fingerprint = (info[kSecCodeInfoUnique] as? Data)?.map { String(format: "%02x", $0) }.joined() ?? "pid-\(pid)-\(UUID().uuidString)"

        // The running code itself, not the file on disk.
        guard SecCodeCheckValidity(code, [], nil) == errSecSuccess else {
            trust = info.isEmpty || identifier == nil ? .broken : .anonymous
            if identifier != nil, (info[kSecCodeInfoCertificates] as? [SecCertificate])?.isEmpty == false { trust = .broken }
            return
        }
        if Self.satisfies(code, "anchor apple") {
            trust = .apple
        } else if Self.satisfies(code, "anchor apple generic"), team != nil {
            trust = .developer(Self.developer(info[kSecCodeInfoCertificates] as? [SecCertificate] ?? []))
        } else {
            trust = .anonymous
        }
    }

    private static func satisfies(_ code: SecCode, _ text: String) -> Bool {
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess else { return false }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }

    /// "Developer ID Application: Brave Software, Inc. (KL8N8XSYF4)" becomes "Brave Software, Inc.".
    private static func developer(_ certificates: [SecCertificate]) -> String {
        guard let leaf = certificates.first, let summary = SecCertificateCopySubjectSummary(leaf) as String? else { return "Unknown developer" }
        var name = summary
        if let colon = name.range(of: ": ") { name = String(name[colon.upperBound...]) }
        if name.hasSuffix(")"), let open = name.range(of: " (", options: .backwards) { name = String(name[..<open.lowerBound]) }
        return name == "Apple Mac OS Application Signing" ? "the App Store" : name
    }
}
