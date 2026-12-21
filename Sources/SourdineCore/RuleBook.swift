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

    private struct Sealed: Codable {
        var version = 1
        var rules: Data
        var seal: Data
    }

    public enum Failure: Error { case brokenSeal }

    public func sealed(with key: SymmetricKey) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let body = try encoder.encode(sorted)
        return try encoder.encode(Sealed(rules: body, seal: Data(HMAC<SHA256>.authenticationCode(for: body, using: key))))
    }

    public init(sealed data: Data, with key: SymmetricKey) throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let file = try decoder.decode(Sealed.self, from: data)
        guard HMAC<SHA256>.isValidAuthenticationCode(file.seal, authenticating: file.rules, using: key) else { throw Failure.brokenSeal }
        for rule in try decoder.decode([Rule].self, from: file.rules) where rule.identity.trust.canBeRemembered {
            rules[rule.identity.key] = rule
        }
    }
}
