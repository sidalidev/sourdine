import CryptoKit
import SourdineCore
import XCTest

final class DecisionTests: XCTestCase {
    private func plan(_ listeners: [Listener], _ choices: [Int32: Choice]) -> Plan { Plan.make(listeners) { choices[$0] } }
    private func through(_ pid: Int32) -> Listener { Listener(pid: pid, throughSourdine: true, direct: false) }
    private func direct(_ pid: Int32) -> Listener { Listener(pid: pid, throughSourdine: false, direct: true) }

    // MARK: Plan

    func testNobodyListeningLeavesTheMicrophoneAlone() {
        XCTAssertEqual(plan([], [:]), Plan())
    }

    func testAnUnknownAppHearsNothingAndIsAskedAbout() {
        let p = plan([through(1)], [:])
        XCTAssertEqual(p.hears, [1: .mute])
        XCTAssertEqual(p.undecided, [1])
        XCTAssertFalse(p.carriesVoice, "the real microphone stays closed")
    }

    func testMutedAndJammedAppsNeverOpenTheRealMicrophone() {
        let p = plan([through(1), through(2)], [1: .mute, 2: .jam])
        XCTAssertEqual(p.hears, [1: .mute, 2: .jam])
        XCTAssertFalse(p.carriesVoice)
        XCTAssertFalse(p.holdsMicrophone)
        XCTAssertEqual(p.undecided, [])
    }

    func testACallGoesOnWhileASpyGetsNothing() {
        let p = plan([through(1), through(2), direct(3)], [1: .allow, 2: .jam])
        XCTAssertEqual(p.hears, [1: .allow, 2: .jam])
        XCTAssertTrue(p.carriesVoice)
        XCTAssertTrue(p.holdsMicrophone, "the one going around Sourdine is shut out")
        XCTAssertEqual(p.undecided, [3])
        XCTAssertEqual(p.alsoSilenced, [])
    }

    func testTheMicrophoneIsHeldDuringACallEvenBeforeAnyoneTries() {
        XCTAssertTrue(plan([through(1)], [1: .allow]).holdsMicrophone)
    }

    func testAnAllowedAppCanUseTheRealMicrophoneDirectly() {
        let p = plan([direct(1)], [1: .allow])
        XCTAssertFalse(p.holdsMicrophone)
        XCTAssertFalse(p.carriesVoice)
        let both = plan([direct(1), through(2)], [1: .allow, 2: .allow])
        XCTAssertFalse(both.holdsMicrophone)
        XCTAssertTrue(both.carriesVoice)
    }

    func testARefusedDirectListenerWinsOverAnAllowedOne() {
        let p = plan([direct(1), direct(2)], [1: .allow])
        XCTAssertTrue(p.holdsMicrophone)
        XCTAssertEqual(p.alsoSilenced, [1], "and the panel says so")
    }

    // MARK: Identity

    func testHelpersBelongToTheirApp() {
        XCTAssertEqual(Paths.enclosingApp(of: "/Applications/Brave Browser.app/Contents/Frameworks/Brave Browser Framework.framework/Versions/1/Helpers/Brave Browser Helper.app/Contents/MacOS/Brave Browser Helper"), "/Applications/Brave Browser.app")
        XCTAssertNil(Paths.enclosingApp(of: "/opt/homebrew/bin/ffmpeg"))
        XCTAssertNil(Paths.enclosingApp(of: "/opt/my.application/tool"))
    }

    func testAFakeAppDoesNotInheritTheChoiceOfTheRealOne() {
        let real = Identity.key(identifier: "us.zoom.xos", team: "BJ4HAAB9B3", trust: .developer("Zoom Video Communications, Inc."), path: "/Applications/zoom.us.app", fingerprint: "aa")
        let otherTeam = Identity.key(identifier: "us.zoom.xos", team: "XXXXXXXXXX", trust: .developer("Someone"), path: "/Applications/zoom.us.app", fingerprint: "bb")
        let unsigned = Identity.key(identifier: "us.zoom.xos", team: nil, trust: .anonymous, path: "/Applications/zoom.us.app", fingerprint: "cc")
        let fakeApple = Identity.key(identifier: "com.apple.FaceTime", team: nil, trust: .anonymous, path: "/tmp/FaceTime.app", fingerprint: "dd")
        XCTAssertEqual(Set([real, otherTeam, unsigned]).count, 3)
        XCTAssertFalse(fakeApple.hasPrefix("apple/"))
    }

    func testOnlyAFewPartsOfMacOSListenWithoutAsking() {
        func apple(_ id: String) -> Identity { Identity(key: "apple/\(id)", name: id, trust: .apple, path: "/System/x") }
        XCTAssertTrue(SystemListeners.includes(apple("com.apple.CoreSpeech")))
        XCTAssertFalse(SystemListeners.includes(apple("com.apple.QuickTimePlayerX")))
        XCTAssertFalse(SystemListeners.includes(apple("com.apple.screencapture")))
        XCTAssertFalse(SystemListeners.includes(apple("com.apple.replayd")), "other apps can listen through it")
        XCTAssertFalse(SystemListeners.includes(Identity(key: "apple/com.apple.CoreSpeech", name: "x", trust: .anonymous, path: "/tmp/x")))
    }

    // MARK: Rules

    private let zoom = Identity(key: "team/BJ4HAAB9B3/us.zoom.xos", name: "Zoom", trust: .developer("Zoom"), path: "/Applications/zoom.us.app")
    private let script = Identity(key: "file//tmp/x#aa", name: "x", trust: .anonymous, path: "/tmp/x")

    func testRulesSurviveARestart() throws {
        let key = SymmetricKey(size: .bits256)
        var book = RuleBook()
        XCTAssertTrue(book.set(.allow, for: zoom, at: Date(timeIntervalSince1970: 1000)))
        let read = try RuleBook(sealed: book.sealed(with: key), with: key)
        XCTAssertEqual(read[zoom.key], .allow)
        XCTAssertEqual(read.sorted, book.sorted)
    }

    func testAProgramWithoutASignatureIsNeverRemembered() {
        var book = RuleBook()
        XCTAssertFalse(book.set(.allow, for: script))
        XCTAssertNil(book[script.key])
    }

    func testAFileEditedBySomeoneElseIsRefused() throws {
        let key = SymmetricKey(size: .bits256)
        var book = RuleBook()
        book.set(.mute, for: zoom)
        let file = try book.sealed(with: key)
        XCTAssertThrowsError(try RuleBook(sealed: file, with: SymmetricKey(size: .bits256)))
        // Same file, one rule turned from mute to allow.
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: file) as? [String: Any])
        let rules = String(decoding: try XCTUnwrap(Data(base64Encoded: object["rules"] as! String)), as: UTF8.self)
        XCTAssertTrue(rules.contains("mute"))
        object["rules"] = Data(rules.replacingOccurrences(of: "mute", with: "allow").utf8).base64EncodedString()
        XCTAssertThrowsError(try RuleBook(sealed: JSONSerialization.data(withJSONObject: object), with: key))
        XCTAssertThrowsError(try RuleBook(sealed: Data("junk".utf8), with: key))
    }

    // MARK: History

    func testHistoryKeepsAMonthAndMergesShortBreaks() {
        var h = History()
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        let call = Visit(name: "Zoom", key: "z", path: "/z", start: t, choice: .allow)
        h.open(call)
        h.close(call.id, at: t + 60)
        XCTAssertEqual(h.reopen(key: "z", now: t + 70), call.id)
        h.close(call.id, at: t + 120)
        XCTAssertNil(h.reopen(key: "z", now: t + 600))
        XCTAssertNil(h.reopen(key: "other", now: t + 121))
        XCTAssertEqual(h.visits.count, 1)
        XCTAssertEqual(h.last("z"), t + 120)
        h.open(Visit(name: "Later", key: "l", path: "/l", start: t + 31 * 86_400, choice: nil))
        XCTAssertEqual(h.visits.map(\.name), ["Later"])
    }

    func testClearingHistoryKeepsWhatIsHappeningNow() {
        var h = History()
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        let old = Visit(name: "Old", key: "o", path: "/o", start: t, choice: .allow)
        h.open(old)
        h.close(old.id, at: t + 5)
        h.open(Visit(name: "Now", key: "n", path: "/n", start: t + 10, choice: nil))
        h.clear()
        XCTAssertEqual(h.visits.map(\.name), ["Now"])
        h.closeAll(at: t + 20)
        XCTAssertEqual(h.visits[0].end, t + 20)
    }
}
