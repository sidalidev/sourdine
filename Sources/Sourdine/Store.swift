import CryptoKit
import Foundation
import Security
import SourdineCore

/// Two small files in Application Support: your choices (sealed) and the history.
struct Store {
    let folder: URL
    /// The tests bring a key of their own: only the app keeps one in the Keychain. A key made by
    /// another program would trust that program, and macOS would ask for your password.
    private let givenKey: SymmetricKey?

    init(folder: URL? = nil, sealKey: SymmetricKey? = nil) {
        self.folder = folder ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Sourdine")
        givenKey = sealKey
        try? FileManager.default.createDirectory(at: self.folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    private var rulesFile: URL { folder.appendingPathComponent("choices.json") }
    private var historyFile: URL { folder.appendingPathComponent("history.json") }
    private var watchRulesFile: URL { folder.appendingPathComponent("camera-and-screen.json") }
    private var watchHistoryFile: URL { folder.appendingPathComponent("camera-and-screen-history.json") }

    // MARK: Choices

    enum Loaded { case fine(RuleBook), changedByAnotherProgram }

    func loadRules() -> Loaded {
        guard let data = try? Data(contentsOf: rulesFile) else { return .fine(RuleBook()) }
        // No key (not the app itself, or the Keychain said no): ask again, and leave the file alone.
        guard let key = sealKey() else { return .fine(RuleBook()) }
        guard let book = try? RuleBook(sealed: data, with: key) else {
            // Keep the refused file: it can tell what tried to change it.
            let kept = folder.appendingPathComponent("choices-refused.json")
            try? FileManager.default.removeItem(at: kept)
            try? FileManager.default.moveItem(at: rulesFile, to: kept)
            return .changedByAnotherProgram
        }
        return .fine(book)
    }

    func save(_ book: RuleBook) {
        guard let key = sealKey(), let data = try? book.sealed(with: key) else { return }
        try? data.write(to: rulesFile, options: .atomic)
    }

    /// The camera and the screen: the same seal, a file of their own.
    enum LoadedWatch { case fine(WatchBook), changedByAnotherProgram }

    func loadWatchRules() -> LoadedWatch {
        guard let data = try? Data(contentsOf: watchRulesFile) else { return .fine(WatchBook()) }
        guard let key = sealKey() else { return .fine(WatchBook()) }
        guard let book = try? WatchBook(sealed: data, with: key) else {
            let kept = folder.appendingPathComponent("camera-and-screen-refused.json")
            try? FileManager.default.removeItem(at: kept)
            try? FileManager.default.moveItem(at: watchRulesFile, to: kept)
            return .changedByAnotherProgram
        }
        return .fine(book)
    }

    func save(_ book: WatchBook) {
        guard let key = sealKey(), let data = try? book.sealed(with: key) else { return }
        try? data.write(to: watchRulesFile, options: .atomic)
    }

    // MARK: History

    func loadHistory() -> History { loadHistory(from: historyFile) }
    func loadWatchHistory() -> History { loadHistory(from: watchHistoryFile) }

    private func loadHistory(from file: URL) -> History {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: file), var history = try? decoder.decode(History.self, from: data) else { return History() }
        let lastSeen = (try? FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date) ?? Date()
        history.closeAll(at: lastSeen)
        history.trim(now: Date())
        return history
    }

    func save(_ history: History) { save(history, to: historyFile) }
    func saveWatchHistory(_ history: History) { save(history, to: watchHistoryFile) }

    private func save(_ history: History, to file: URL) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try? encoder.encode(history).write(to: file, options: .atomic)
    }

    // MARK: Notes for the keeper

    var notes: URL { folder }

    func read<T: Decodable>(_ type: T.Type, _ name: String) -> T? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? Data(contentsOf: folder.appendingPathComponent(name))).flatMap { try? decoder.decode(T.self, from: $0) }
    }

    func write<T: Encodable>(_ value: T, _ name: String) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try? encoder.encode(value).write(to: folder.appendingPathComponent(name), options: .atomic)
    }

    func remove(_ name: String) { try? FileManager.default.removeItem(at: folder.appendingPathComponent(name)) }

    // MARK: Seal

    /// The key, in the login Keychain: macOS only gives it back to an app with Sourdine's signature.
    /// Only the app itself uses it. A key made by any other program (a test, a build run from a
    /// terminal) would trust that program, and that program could then sign choices of its own.
    ///
    /// Since 0.2.1 the key has a new name. Earlier ones could, on a Mac where Sourdine's tests had run,
    /// also be read by Apple's test runner: at the first start, the choices move to a new key that only
    /// Sourdine can read, and each old key is deleted once its choices have moved.
    private static let service = "dev.sidali.sourdine"
    private static let account = "seal-2"
    private static let oldAccounts = ["seal", "choices-seal"]
    private static let lock = NSLock()

    static var isTheApp: Bool { Bundle.main.bundleIdentifier == "dev.sidali.sourdine" && Bundle.main.bundleURL.pathExtension == "app" }

    private func sealKey() -> SymmetricKey? {
        if let givenKey { return givenKey }
        guard Self.isTheApp else { return nil }
        Self.lock.lock()
        defer { Self.lock.unlock() }
        switch Self.readKey(Self.account) {
        case .found(let key): return key
        case .failed: return nil
        case .missing: break
        }
        let new = SymmetricKey(size: .bits256)
        guard Self.addKey(new, Self.account) else { return nil }
        for old in Self.oldAccounts {
            var read = Self.quietly { Self.readKey(old) }
            // macOS wants to ask you: then ask, once. Losing your choices would be worse.
            if case .failed = read { read = Self.readKey(old) }
            guard case .found(let key) = read else { continue }
            reseal(from: key, to: new)
            // Only once its choices have moved: a key that couldn't be read stays, with what it sealed.
            _ = Self.quietly { SecItemDelete(Self.query(old) as CFDictionary) }
        }
        return new
    }

    /// Both files of choices, from one key to another. A file the old key doesn't open stays as it is,
    /// and is refused at the next start like any file another program changed.
    func reseal(from old: SymmetricKey, to new: SymmetricKey) {
        if let data = try? Data(contentsOf: rulesFile), let book = try? RuleBook(sealed: data, with: old), let again = try? book.sealed(with: new) {
            try? again.write(to: rulesFile, options: .atomic)
        }
        if let data = try? Data(contentsOf: watchRulesFile), let book = try? WatchBook(sealed: data, with: old), let again = try? book.sealed(with: new) {
            try? again.write(to: watchRulesFile, options: .atomic)
        }
    }

    private enum Read { case found(SymmetricKey), missing, failed }

    private static func query(_ account: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
    }

    private static func readKey(_ account: String) -> Read {
        var found: CFTypeRef?
        let status = SecItemCopyMatching(query(account).merging([kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]) { $1 } as CFDictionary, &found)
        if status == errSecSuccess, let data = found as? Data, data.count == 32 { return .found(SymmetricKey(data: data)) }
        return status == errSecItemNotFound ? .missing : .failed
    }

    private static func addKey(_ key: SymmetricKey, _ account: String) -> Bool {
        let data = key.withUnsafeBytes { Data($0) }
        let item = query(account).merging([kSecValueData: data, kSecAttrLabel: "Sourdine: seal of your choices"]) { $1 }
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    /// Without any dialog: where macOS would ask you, the call fails instead.
    private static func quietly<T>(_ work: () -> T) -> T {
        SecKeychainSetUserInteractionAllowed(false)
        defer { SecKeychainSetUserInteractionAllowed(true) }
        return work()
    }
}
