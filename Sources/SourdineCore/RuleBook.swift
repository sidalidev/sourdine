import CryptoKit
import Foundation

public struct Rule: Codable, Equatable, Identifiable, Sendable {
    public var identity: Identity
    public var choice: Choice
    public var decided: Date
    public var id: String { identity.key }

    public init(identity: Identity, choice: Choice, decided: Date) {
        self.identity = identity
        self.choice = choice
        self.decided = decided
    }
}

/// Your choices, kept in a file sealed with a key only Sourdine can read from the Keychain:
/// a program that adds itself to the file breaks the seal, and Sourdine starts asking again.
public struct RuleBook: Sendable {
    public private(set) var rules: [String: Rule] = [:]

    public init() {}

    public subscript(_ key: String) -> Choice? { rules[key]?.choice }

    public var sorted: [Rule] {
        rules.values.sorted { $0.identity.name.localizedCaseInsensitiveCompare($1.identity.name) == .orderedAscending }
    }

    /// False when the signature can't prove who it is: the choice then only holds until the program quits.
    @discardableResult
    public mutating func set(_ choice: Choice, for identity: Identity, at date: Date = Date()) -> Bool {
        guard identity.trust.canBeRemembered else { return false }
        rules[identity.key] = Rule(identity: identity, choice: choice, decided: date)
        return true
    }

    public mutating func forget(_ key: String) { rules[key] = nil }

    // MARK: File

    public typealias Failure = Seal.Failure

    public func sealed(with key: SymmetricKey) throws -> Data { try Seal.close(sorted, with: key) }

    public init(sealed data: Data, with key: SymmetricKey) throws {
        for rule in try Seal.open([Rule].self, from: data, with: key) where rule.identity.trust.canBeRemembered {
            rules[rule.identity.key] = rule
        }
    }
}

/// A list of choices in a file, with a code that only the holder of the key can make (HMAC-SHA256).
public enum Seal {
    private struct File: Codable {
        var version = 1
        var rules: Data
        var seal: Data
    }

    public enum Failure: Error { case brokenSeal }

    public static func close<T: Encodable>(_ value: T, with key: SymmetricKey) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let body = try encoder.encode(value)
        return try encoder.encode(File(rules: body, seal: Data(HMAC<SHA256>.authenticationCode(for: body, using: key))))
    }

    public static func open<T: Decodable>(_ type: T.Type, from data: Data, with key: SymmetricKey) throws -> T {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let file = try decoder.decode(File.self, from: data)
        guard HMAC<SHA256>.isValidAuthenticationCode(file.seal, authenticating: file.rules, using: key) else { throw Failure.brokenSeal }
        return try decoder.decode(T.self, from: file.rules)
    }
}
