import CryptoKit
import Foundation
import Security
import SourdineCore

/// Two small files in Application Support: your choices (sealed) and the history.
struct Store {
    let folder: URL

    init(folder: URL? = nil) {
        self.folder = folder ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Sourdine")
        try? FileManager.default.createDirectory(at: self.folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    private var rulesFile: URL { folder.appendingPathComponent("choices.json") }
    private var historyFile: URL { folder.appendingPathComponent("history.json") }

    // MARK: Choices

    enum Loaded { case fine(RuleBook), changedByAnotherProgram }

    func loadRules() -> Loaded {
        guard let data = try? Data(contentsOf: rulesFile) else { return .fine(RuleBook()) }
        guard let key = sealKey(), let book = try? RuleBook(sealed: data, with: key) else {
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

    // MARK: History

    func loadHistory() -> History {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: historyFile), var history = try? decoder.decode(History.self, from: data) else { return History() }
        let lastSeen = (try? FileManager.default.attributesOfItem(atPath: historyFile.path)[.modificationDate] as? Date) ?? Date()
        history.closeAll(at: lastSeen)
        history.trim(now: Date())
        return history
    }

    func save(_ history: History) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try? encoder.encode(history).write(to: historyFile, options: .atomic)
    }

    // MARK: Seal

    /// A random key in the login Keychain. macOS only gives it back to an app with Sourdine's signature.
    private func sealKey() -> SymmetricKey? {
        let item: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: "dev.sidali.sourdine", kSecAttrAccount: "choices-seal"]
        var found: CFTypeRef?
        let status = SecItemCopyMatching(item.merging([kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]) { $1 } as CFDictionary, &found)
        if status == errSecSuccess, let data = found as? Data, data.count == 32 { return SymmetricKey(data: data) }
        guard status == errSecItemNotFound else { return nil }
        let key = SymmetricKey(size: .bits256)
        let data = key.withUnsafeBytes { Data($0) }
        let added = SecItemAdd(item.merging([kSecValueData: data, kSecAttrLabel: "Sourdine: seal of your choices"]) { $1 } as CFDictionary, nil)
        return added == errSecSuccess ? key : nil
    }
}
