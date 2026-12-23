import CryptoKit
import SourdineCore
import XCTest
@testable import Sourdine

/// The files of choices, moved from one key to another. No Keychain here: the tests bring their keys.
final class StoreTests: XCTestCase {
    private var folder: URL!

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("sourdine-store-\(UUID().uuidString)")
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func identity(_ name: String) -> Identity {
        Identity(key: "team/AB/com.example.\(name.lowercased())", name: name, trust: .developer("Example"), path: "/Applications/\(name).app")
    }

    func testChoicesMoveToTheNewKeyAndStayTheSame() throws {
        let old = SymmetricKey(size: .bits256), new = SymmetricKey(size: .bits256)
        var rules = RuleBook()
        rules.set(.allow, for: identity("Dictate"))
        var watch = WatchBook()
        watch.set(.allow, for: identity("Bar"), sensor: .screen)
        let before = Store(folder: folder, sealKey: old)
        before.save(rules)
        before.save(watch)

        before.reseal(from: old, to: new)

        let after = Store(folder: folder, sealKey: new)
        guard case .fine(let movedRules) = after.loadRules(), case .fine(let movedWatch) = after.loadWatchRules() else {
            return XCTFail("the new key opens both files")
        }
        // Same choices (the file keeps times to the second).
        XCTAssertEqual(movedRules.sorted.map(\.identity), rules.sorted.map(\.identity))
        XCTAssertEqual(movedRules.sorted.map(\.choice), [.allow])
        XCTAssertEqual(movedWatch.sorted.map(\.id), watch.sorted.map(\.id))
        XCTAssertEqual(movedWatch.sorted.map(\.verdict), [.allow])
    }

    func testAFileTheOldKeyDoesntOpenIsStillRefused() throws {
        let old = SymmetricKey(size: .bits256), new = SymmetricKey(size: .bits256)
        var rules = RuleBook()
        rules.set(.allow, for: identity("Spy"))
        Store(folder: folder, sealKey: SymmetricKey(size: .bits256)).save(rules) // sealed by someone else

        Store(folder: folder, sealKey: old).reseal(from: old, to: new)

        guard case .changedByAnotherProgram = Store(folder: folder, sealKey: new).loadRules() else {
            return XCTFail("moving keys never blesses a file it couldn't check")
        }
    }
}
