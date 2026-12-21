import CryptoKit
import Foundation

/// The pieces of the update check that don't need the app: versions, signatures, unpacking, checks.
/// See SECURITY.md.
public enum UpdateCheck {
    public static let bundleIdentifier = "dev.sidali.sourdine"
    public static let latestReleaseURL = URL(string: "https://api.github.com/repos/sidalidev/sourdine/releases/latest")!
    /// Raw Ed25519 public key that signs every release zip.
    public static let publicKeyBase64 = "dksGem8L/KZ0GCFfbO4WivGG0jDbd/7t42aCfULRqgk="
    public static let downloadHosts: Set<String> = ["github.com", "objects.githubusercontent.com", "release-assets.githubusercontent.com"]
    public static let maxZipBytes = 200 * 1024 * 1024
    public static let maxSignatureBytes = 1024

    public struct Release: Equatable, Sendable {
        public let version: String
        public let zipURL: URL
        public let signatureURL: URL
    }

    public enum Failure: LocalizedError, Equatable {
        case badSignature, badDownload, badArchive, wrongApp, cannotReplace

        public var errorDescription: String? {
            switch self {
            case .badSignature: "The update's signature doesn't match, so Sourdine didn't install it."
            case .badDownload: "The update didn't download completely. Sourdine will try again later."
            case .badArchive: "The update file isn't a valid Sourdine app, so Sourdine didn't install it."
            case .wrongApp: "The update contains a different app or version than announced, so Sourdine didn't install it."
            case .cannotReplace: "Sourdine can't replace itself in this folder. Move Sourdine to Applications, or install the update with the installer in the README."
            }
        }
    }

    // MARK: Versions

    public static func components(_ version: String) -> [Int] {
        var v = version.trimmingCharacters(in: .whitespaces)
        if v.hasPrefix("v") || v.hasPrefix("V") { v.removeFirst() }
        if let dash = v.firstIndex(of: "-") { v = String(v[..<dash]) }
        return v.split(separator: ".").map { Int($0) ?? 0 }
    }

    /// True when `remote` is a higher version than `current` (1.10.0 > 1.9.3).
    public static func isNewer(_ remote: String, than current: String) -> Bool {
        let a = components(remote), b = components(current)
        guard !a.isEmpty else { return false }
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    // MARK: Release metadata

    /// Reads GitHub's "latest release" answer. Only assets named Sourdine-<version>.zip and .zip.sig count.
    public static func parseLatest(_ data: Data) -> Release? {
        struct Asset: Decodable { let name: String; let browser_download_url: String }
        struct Latest: Decodable { let tag_name: String; let draft: Bool?; let prerelease: Bool?; let assets: [Asset] }
        guard let latest = try? JSONDecoder().decode(Latest.self, from: data),
              latest.draft != true, latest.prerelease != true else { return nil }
        let version = components(latest.tag_name).map(String.init).joined(separator: ".")
        guard !version.isEmpty else { return nil }
        let zipName = "Sourdine-\(version).zip"
        guard let zip = latest.assets.first(where: { $0.name == zipName }).flatMap({ URL(string: $0.browser_download_url) }),
              let sig = latest.assets.first(where: { $0.name == zipName + ".sig" }).flatMap({ URL(string: $0.browser_download_url) }),
              isAllowedDownload(zip), isAllowedDownload(sig) else { return nil }
        return Release(version: version, zipURL: zip, signatureURL: sig)
    }

    /// HTTPS, and only GitHub's own download hosts (the first URL and every redirect).
    public static func isAllowedDownload(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else { return false }
        return downloadHosts.contains(host) && url.user == nil && url.password == nil
    }

    // MARK: Signature

    /// Checks a base64 Ed25519 signature of the zip bytes against the embedded key.
    public static func verifySignature(of data: Data, signatureBase64: String, publicKeyBase64: String = publicKeyBase64) -> Bool {
        let trimmed = signatureBase64.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let signature = Data(base64Encoded: trimmed), signature.count == 64,
              let raw = Data(base64Encoded: publicKeyBase64),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw) else { return false }
        return key.isValidSignature(signature, for: data)
    }

    // MARK: Unpacking

    /// Unzips with ditto into a new empty folder inside `workFolder`, and returns the Sourdine.app inside.
    public static func unpack(zip: URL, into workFolder: URL) throws -> URL {
        let fm = FileManager.default
        let target = workFolder.appendingPathComponent("unpacked-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-x", "-k", zip.path, target.path]
        ditto.standardOutput = FileHandle.nullDevice
        ditto.standardError = FileHandle.nullDevice
        try ditto.run()
        ditto.waitUntilExit()
        guard ditto.terminationStatus == 0 else { throw Failure.badArchive }
        let items = try fm.contentsOfDirectory(atPath: target.path).filter { $0 != "__MACOSX" }
        guard items == ["Sourdine.app"] else { throw Failure.badArchive }
        return target.appendingPathComponent("Sourdine.app", isDirectory: true)
    }

    /// The unpacked app must be Sourdine, at the announced version, with no link pointing outside of it.
    public static func validate(app: URL, expectedVersion: String, bundleIdentifier: String = bundleIdentifier) throws {
        let fm = FileManager.default
        let root = app.resolvingSymlinksInPath().standardizedFileURL.path
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: root, isDirectory: &isDir), isDir.boolValue,
              (try? fm.destinationOfSymbolicLink(atPath: app.path)) == nil else { throw Failure.badArchive }

        guard let walker = fm.enumerator(atPath: app.path) else { throw Failure.badArchive }
        for case let relative as String in walker {
            let path = app.appendingPathComponent(relative).path
            guard let dest = try? fm.destinationOfSymbolicLink(atPath: path) else { continue }
            if dest.hasPrefix("/") { throw Failure.badArchive }
            let resolved = URL(fileURLWithPath: (path as NSString).deletingLastPathComponent)
                .appendingPathComponent(dest).standardizedFileURL.path
            if !(resolved == root || resolved.hasPrefix(root + "/")) { throw Failure.badArchive }
        }

        let plistURL = app.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw Failure.badArchive
        }
        guard plist["CFBundleIdentifier"] as? String == bundleIdentifier,
              plist["CFBundleShortVersionString"] as? String == expectedVersion else { throw Failure.wrongApp }
        let exe = plist["CFBundleExecutable"] as? String ?? ""
        guard !exe.isEmpty, fm.isExecutableFile(atPath: app.appendingPathComponent("Contents/MacOS/\(exe)").path) else {
            throw Failure.badArchive
        }
    }

    /// Full offline check of a downloaded update: signature, unpack, app identity. Returns the unpacked app.
    public static func checkDownloaded(zip: URL, signature: String, expectedVersion: String,
                                       workFolder: URL, publicKeyBase64: String = publicKeyBase64) throws -> URL {
        guard let data = try? Data(contentsOf: zip, options: .mappedIfSafe), data.count <= maxZipBytes else { throw Failure.badDownload }
        guard verifySignature(of: data, signatureBase64: signature, publicKeyBase64: publicKeyBase64) else { throw Failure.badSignature }
        let app = try unpack(zip: zip, into: workFolder)
        try validate(app: app, expectedVersion: expectedVersion)
        return app
    }
}
