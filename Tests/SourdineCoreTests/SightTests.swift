import CryptoKit
import SourdineCore
import XCTest

/// The camera, the screen, and Sourdine coming back when something stops it.
final class SightTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    // Lines in the shape macOS writes them (tccd), with made-up apps.
    private func lines(_ id: String, service: String, preflight: Bool = false, accessing: (String, Int32, String)?,
                       requesting: (String, Int32, String), value: Int = 2) -> [String] {
        func process(_ p: (String, Int32, String)) -> String {
            "TCCDProcess: identifier=\(p.0), pid=\(p.1), auid=501, euid=501, binary_path=\(p.2)"
        }
        var roles: [String] = []
        if let accessing { roles.append("accessing={\(process(accessing))}") }
        roles.append("requesting={\(process(requesting))}")
        return [
            "AUTHREQ_CTX: msgID=\(id), function=TCCAccessRequest, service=\(service), preflight=\(preflight ? "yes" : "no"), query=1, client_dict=(null), daemon_dict=<private>",
            "AUTHREQ_ATTRIBUTION: msgID=\(id), attribution={\(roles.joined(separator: ", ")), },",
            "AUTHREQ_RESULT: msgID=\(id), authValue=\(value), authReason=4, authVersion=1, desired_auth=0, error=(null),",
        ]
    }

    private let replayd = ("com.apple.replayd", Int32(540), "/usr/libexec/replayd")
    private let windowServer = ("com.apple.WindowServer", Int32(406), "/System/Library/PrivateFrameworks/SkyLight.framework/Resources/WindowServer")
    private let recorder = ("com.example.recorder", Int32(812), "/Applications/Recorder, Pro.app/Contents/MacOS/Recorder")
    private let camApp = ("com.example.meet", Int32(901), "/Applications/Meet.app/Contents/MacOS/Meet")

    private func read(_ lines: [String], at time: Date? = nil) -> [PermissionCheck] {
        var log = PermissionLog()
        return lines.compactMap { log.read($0, at: time ?? t0) }
    }

    private func app(_ name: String, _ key: String, trust: Trust = .developer("Example Inc.")) -> Identity {
        Identity(key: key, name: name, trust: trust, path: "/Applications/\(name).app")
    }

    // MARK: Reading the log

    func testAPictureOfTheScreenIsPutBackTogetherFromThreeLines() throws {
        let checks = read(lines("812.7", service: "kTCCServiceScreenCapture", accessing: recorder, requesting: replayd))
        let check = try XCTUnwrap(checks.first)
        XCTAssertEqual(checks.count, 1)
        XCTAssertEqual(check.sensor, .screen)
        XCTAssertEqual(check.accessing.identifier, "com.example.recorder")
        XCTAssertEqual(check.accessing.pid, 812)
        XCTAssertEqual(check.accessing.path, "/Applications/Recorder, Pro.app/Contents/MacOS/Recorder", "a comma in the path doesn't cut it")
        XCTAssertEqual(check.requesting.identifier, "com.apple.replayd")
        XCTAssertTrue(check.allowed)
        XCTAssertTrue(check.takesAPictureOfTheScreen)
    }

    func testAnAppOnlyAskingForItselfTakesNoPicture() throws {
        let check = try XCTUnwrap(read(lines("70.1", service: "kTCCServiceScreenCapture", preflight: true, accessing: nil, requesting: recorder)).first)
        XCTAssertEqual(check.accessing, check.requesting, "with no other process named, it's the one asking")
        XCTAssertFalse(check.takesAPictureOfTheScreen)
    }

    func testARefusedPictureIsNotAPicture() throws {
        let check = try XCTUnwrap(read(lines("406.3", service: "kTCCServiceScreenCapture", preflight: true, accessing: recorder,
                                             requesting: windowServer, value: 1)).first)
        XCTAssertFalse(check.allowed)
        XCTAssertFalse(check.takesAPictureOfTheScreen)
    }

    func testOtherPermissionsAreLeftOut() {
        XCTAssertTrue(read(lines("12.1", service: "kTCCServiceAccessibility", accessing: recorder, requesting: windowServer)).isEmpty)
        XCTAssertTrue(read(lines("12.2", service: "kTCCServiceListenEvent", accessing: nil, requesting: recorder)).isEmpty)
    }

    func testInterleavedChecksStayApart() {
        let a = lines("1.1", service: "kTCCServiceScreenCapture", accessing: recorder, requesting: replayd)
        let b = lines("2.1", service: "kTCCServiceCamera", accessing: camApp, requesting: ("com.apple.cameracaptured", 626, "/usr/libexec/cameracaptured"))
        let checks = read([a[0], b[0], b[1], a[1], b[2], a[2]])
        XCTAssertEqual(checks.map(\.sensor), [.camera, .screen])
        XCTAssertEqual(checks.map(\.accessing.pid), [901, 812])
    }

    func testAResultWithoutItsFirstLineIsIgnored() {
        XCTAssertTrue(read(Array(lines("5.5", service: "kTCCServiceCamera", accessing: camApp, requesting: camApp).dropFirst())).isEmpty)
    }

    // MARK: Camera

    private func cameraCheck(_ pid: Int32 = 901, at time: Date) -> PermissionCheck {
        var log = PermissionLog()
        let all = lines("\(pid).9", service: "kTCCServiceCamera", accessing: ("com.example.meet", pid, "/Applications/Meet.app/Contents/MacOS/Meet"),
                        requesting: ("com.apple.cameracaptured", 626, "/usr/libexec/cameracaptured"))
        return all.compactMap { log.read($0, at: time) }.first!
    }

    func testTheAppThatGotReadyIsTheOneThatTurnedTheCameraOn() throws {
        var s = Sightings()
        let meet = app("Meet", "team/AB/com.example.meet")
        XCTAssertEqual(s.checked(cameraCheck(at: t0), identity: meet, openedBy: nil), [], "a check alone turns nothing on")
        XCTAssertTrue(s.asks.isEmpty)
        _ = s.cameras(running: ["FaceTime HD Camera"], at: t0.addingTimeInterval(0.4))
        let ask = try XCTUnwrap(s.asks.first)
        XCTAssertEqual(ask.identity.name, "Meet")
        XCTAssertEqual(ask.sensor, .camera)
        XCTAssertFalse(ask.guessed)
        XCTAssertEqual(s.now.map(\.identity.name), ["Meet"])
        XCTAssertEqual(s.history.visits.first?.watched, .camera)
        XCTAssertNil(s.history.visits.first?.end)

        _ = s.cameras(running: [], at: t0.addingTimeInterval(60))
        XCTAssertTrue(s.now.isEmpty)
        XCTAssertEqual(s.history.visits.first?.end, t0.addingTimeInterval(60))
        XCTAssertEqual(s.asks.first?.active, false, "the alert stays, to decide for next time")
    }

    func testACameraTurnedOnWithoutAFreshCheckIsAGuessOrUnknown() throws {
        var s = Sightings()
        _ = s.cameras(running: ["FaceTime HD Camera"], at: t0)
        XCTAssertEqual(s.asks.first?.unknown, true, "nobody asked: Sourdine says it doesn't know")
        _ = s.cameras(running: [], at: t0.addingTimeInterval(5))
        XCTAssertEqual(s.asks.first?.active, false, "still shown after the camera turned off: it happened")
        s.dismiss(Sightings.unknownKey + "@0", sensor: .camera, at: t0.addingTimeInterval(6))

        _ = s.checked(cameraCheck(at: t0.addingTimeInterval(10)), identity: app("Meet", "team/AB/com.example.meet"), openedBy: nil)
        _ = s.cameras(running: ["FaceTime HD Camera"], at: t0.addingTimeInterval(600))
        let guess = try XCTUnwrap(s.now.first)
        XCTAssertEqual(guess.identity.name, "Meet")
        XCTAssertTrue(guess.guessed, "macOS didn't ask again this time: the last one that asked")
    }

    func testANameArrivingLateReplacesTheUnknown() {
        var s = Sightings()
        _ = s.cameras(running: ["FaceTime HD Camera"], at: t0)
        _ = s.checked(cameraCheck(at: t0.addingTimeInterval(0.2)), identity: app("Meet", "team/AB/com.example.meet"), openedBy: nil)
        XCTAssertEqual(s.now.map(\.identity.name), ["Meet"])
        XCTAssertEqual(s.asks.map(\.identity.name), ["Meet"])
        XCTAssertEqual(s.history.visits.map(\.name), ["Meet"], "no visit left for the unknown one")
    }

    func testAllowingIsRememberedAndQuiet() {
        var s = Sightings()
        let meet = app("Meet", "team/AB/com.example.meet")
        _ = s.checked(cameraCheck(at: t0), identity: meet, openedBy: nil)
        _ = s.cameras(running: ["FaceTime HD Camera"], at: t0)
        XCTAssertEqual(s.decide(meet.key, sensor: .camera, .allow, remember: true, at: t0), [.saveRules])
        XCTAssertTrue(s.asks.isEmpty)
        _ = s.cameras(running: [], at: t0.addingTimeInterval(30))

        _ = s.checked(cameraCheck(at: t0.addingTimeInterval(100)), identity: meet, openedBy: nil)
        _ = s.cameras(running: ["FaceTime HD Camera"], at: t0.addingTimeInterval(100))
        XCTAssertTrue(s.asks.isEmpty, "allowed: no alert next time")
        XCTAssertEqual(s.now.first?.verdict, .allow)
    }

    func testABlockedAppIsStoppedNowAndEveryTimeItTriesAgain() throws {
        var s = Sightings()
        let spy = app("Helper", "team/ZZ/com.example.helper")
        _ = s.checked(cameraCheck(77, at: t0), identity: spy, openedBy: "Terminal")
        _ = s.cameras(running: ["FaceTime HD Camera"], at: t0)
        let actions = s.decide(spy.key, sensor: .camera, .block, remember: true, at: t0)
        XCTAssertTrue(actions.contains(.stop(pid: 77, name: "Helper")))
        XCTAssertTrue(actions.contains(.saveRules))
        XCTAssertTrue(s.asks.isEmpty)
        _ = s.ended(77, at: t0.addingTimeInterval(0.3))
        _ = s.cameras(running: [], at: t0.addingTimeInterval(0.3))

        // It comes back as a new process.
        _ = s.checked(cameraCheck(78, at: t0.addingTimeInterval(50)), identity: spy, openedBy: "Terminal")
        let again = s.cameras(running: ["FaceTime HD Camera"], at: t0.addingTimeInterval(50))
        XCTAssertTrue(again.contains(.stop(pid: 78, name: "Helper")))
        let ask = try XCTUnwrap(s.asks.first)
        XCTAssertTrue(ask.stopped, "you are told it tried again")
        XCTAssertEqual(s.history.visits.first?.verdict, .block)
    }

    func testAnUnsignedAppIsBlockedOnlyUntilItQuits() {
        var s = Sightings()
        let stranger = app("tool", "file/tmp/tool#abc", trust: .anonymous)
        _ = s.checked(cameraCheck(5, at: t0), identity: stranger, openedBy: nil)
        _ = s.cameras(running: ["FaceTime HD Camera"], at: t0)
        let handle = Sightings.handle(stranger, pid: 5)
        let actions = s.decide(handle, sensor: .camera, .block, remember: true, at: t0)
        XCTAssertFalse(actions.contains(.saveRules), "its signature proves nothing: never remembered")
        XCTAssertTrue(actions.contains(.stop(pid: 5, name: "tool")))
        XCTAssertTrue(s.book.rules.isEmpty)
    }

    func testAnAppAskingForItselfRightBeforeTheCameraIsNamed() throws {
        // Photo Booth: one check, made by the app for itself, a second before the light turns on.
        var log = PermissionLog()
        let check = try XCTUnwrap(lines("4091.3", service: "kTCCServiceCamera", preflight: true, accessing: nil,
                                        requesting: ("com.apple.PhotoBooth", 4091, "/System/Applications/Photo Booth.app/Contents/MacOS/Photo Booth"))
            .compactMap { log.read($0, at: t0) }.first)
        XCTAssertTrue(check.opensTheCamera)
        var s = Sightings()
        _ = s.checked(check, identity: Identity(key: "apple/com.apple.PhotoBooth", name: "Photo Booth", trust: .apple, path: "/System/Applications/Photo Booth.app"), openedBy: nil)
        _ = s.cameras(running: ["FaceTime HD Camera"], at: t0.addingTimeInterval(1.2))
        XCTAssertEqual(s.asks.first?.identity.name, "Photo Booth")
        XCTAssertEqual(s.asks.first?.guessed, false)
    }

    func testTheCameraServicesOfMacOSRaiseNoAlert() {
        var s = Sightings()
        var log = PermissionLog()
        let check = lines("626.1", service: "kTCCServiceCamera", accessing: nil, requesting: ("com.apple.cameracaptured", 626, "/usr/libexec/cameracaptured"))
            .compactMap { log.read($0, at: t0) }.first!
        _ = s.checked(check, identity: Identity(key: "apple/com.apple.cameracaptured", name: "cameracaptured", trust: .apple, path: "/usr/libexec/cameracaptured"), openedBy: nil)
        _ = s.cameras(running: ["FaceTime HD Camera"], at: t0)
        XCTAssertEqual(s.asks.first?.unknown, true, "not attributed to macOS itself")
    }

    // MARK: Screen

    private func picture(_ pid: Int32 = 812, at time: Date, by requester: (String, Int32, String)? = nil) -> PermissionCheck {
        var log = PermissionLog()
        return lines("\(pid).\(Int(time.timeIntervalSince1970))", service: "kTCCServiceScreenCapture",
                     accessing: ("com.example.recorder", pid, "/Applications/Recorder.app/Contents/MacOS/Recorder"),
                     requesting: requester ?? replayd).compactMap { log.read($0, at: time) }.first!
    }

    func testAPictureOfTheScreenRaisesOneAlertAndFadesAway() throws {
        var s = Sightings()
        let rec = app("Recorder", "team/RR/com.example.recorder")
        XCTAssertEqual(s.checked(picture(at: t0), identity: rec, openedBy: nil), [.saveHistory])
        for i in 1...5 { _ = s.checked(picture(at: t0.addingTimeInterval(Double(i))), identity: rec, openedBy: nil) }
        XCTAssertEqual(s.asks.count, 1, "one alert for a burst of pictures")
        XCTAssertEqual(s.asks.first?.last, t0.addingTimeInterval(5))
        XCTAssertEqual(s.history.visits.count, 1)
        XCTAssertEqual(s.history.visits.first?.end, t0.addingTimeInterval(5))
        s.tick(at: t0.addingTimeInterval(200))
        XCTAssertTrue(s.now.isEmpty)
        XCTAssertEqual(s.asks.first?.active, false)
    }

    func testDecideLaterKeepsQuietForAnHour() {
        var s = Sightings()
        let rec = app("Recorder", "team/RR/com.example.recorder")
        _ = s.checked(picture(at: t0), identity: rec, openedBy: nil)
        s.dismiss(rec.key, sensor: .screen, at: t0)
        _ = s.checked(picture(at: t0.addingTimeInterval(600)), identity: rec, openedBy: nil)
        XCTAssertTrue(s.asks.isEmpty, "it takes pictures every few minutes: no alert each time")
        XCTAssertEqual(s.now.count, 1, "still listed")
        _ = s.checked(picture(at: t0.addingTimeInterval(4000)), identity: rec, openedBy: nil)
        XCTAssertEqual(s.asks.count, 1, "asked again an hour later")
    }

    func testYourOwnScreenshotsRaiseNoAlert() {
        var s = Sightings()
        var log = PermissionLog()
        let shot = lines("406.8", service: "kTCCServiceScreenCapture", preflight: true,
                         accessing: ("com.apple.screencaptureui", 90, "/System/Library/CoreServices/screencaptureui.app/Contents/MacOS/screencaptureui"),
                         requesting: windowServer).compactMap { log.read($0, at: t0) }.first!
        let identity = Identity(key: "apple/com.apple.screencaptureui", name: "screencaptureui", trust: .apple, path: "/System/Library/CoreServices/screencaptureui.app")
        XCTAssertEqual(s.checked(shot, identity: identity, openedBy: nil), [])
        XCTAssertTrue(s.asks.isEmpty)
        XCTAssertTrue(s.history.visits.isEmpty)
    }

    func testBlockingAScreenRecorderStopsItWhenItTakesAPicture() {
        var s = Sightings()
        let rec = app("Recorder", "team/RR/com.example.recorder")
        XCTAssertEqual(s.setRule(rec, sensor: .screen, .block, at: t0), [.saveRules])
        let actions = s.checked(picture(at: t0.addingTimeInterval(1), by: windowServer), identity: rec, openedBy: nil)
        XCTAssertTrue(actions.contains(.stop(pid: 812, name: "Recorder")))
        XCTAssertEqual(s.asks.first?.stopped, true)
    }

    func testTheCameraAndTheScreenHaveTheirOwnChoices() {
        var s = Sightings()
        let rec = app("Recorder", "team/RR/com.example.recorder")
        _ = s.setRule(rec, sensor: .camera, .allow, at: t0)
        _ = s.checked(picture(at: t0), identity: rec, openedBy: nil)
        XCTAssertEqual(s.asks.map(\.sensor), [.screen], "allowed for the camera, still asked about the screen")
    }

    // MARK: Files

    func testChoicesSurviveTheirFileAndABrokenSealIsRefused() throws {
        var book = WatchBook()
        book.set(.block, for: app("Recorder", "team/RR/com.example.recorder"), sensor: .screen, at: t0)
        book.set(.allow, for: app("Meet", "team/AB/com.example.meet"), sensor: .camera, at: t0)
        XCTAssertFalse(book.set(.allow, for: app("tool", "file/x#1", trust: .broken), sensor: .camera))
        let key = SymmetricKey(size: .bits256)
        let data = try book.sealed(with: key)
        let back = try WatchBook(sealed: data, with: key)
        XCTAssertEqual(back.sorted, book.sorted)
        XCTAssertEqual(back[.screen, "team/RR/com.example.recorder"], .block)
        XCTAssertThrowsError(try WatchBook(sealed: data, with: SymmetricKey(size: .bits256)))
        // Another program turns "block" into "allow" and keeps the old seal.
        var file = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let body = try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(file["rules"] as? String)))
        let changed = String(decoding: body, as: UTF8.self).replacingOccurrences(of: "\"block\"", with: "\"allow\"")
        XCTAssertNotEqual(Data(changed.utf8), body)
        file["rules"] = Data(changed.utf8).base64EncodedString()
        XCTAssertThrowsError(try WatchBook(sealed: try JSONSerialization.data(withJSONObject: file), with: key))
    }

    func testOldMicrophoneVisitsStillRead() throws {
        let old = #"{"visits":[{"id":"7C0A8C1C-0D9C-4D3C-9D1B-2B1F7E0C2A11","name":"Zoom","key":"team/BJ/us.zoom.xos","path":"/Applications/zoom.us.app","start":"2026-12-21T09:00:00Z","end":"2026-12-21T09:30:00Z","choice":"allow"}]}"#
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let history = try decoder.decode(History.self, from: Data(old.utf8))
        XCTAssertEqual(history.visits.first?.watched, .microphone)
        XCTAssertNil(history.visits.first?.verdict)
    }

    // MARK: Keeper

    func testTheKeeperBringsSourdineBackUnlessYouQuitIt() {
        XCTAssertTrue(Keeper.shouldStart(after: nil, session: 7, now: t0))
        let quit = Keeper.Quit(reason: .menu, session: 7, at: t0)
        XCTAssertFalse(Keeper.shouldStart(after: quit, session: 7, now: t0.addingTimeInterval(3600)), "you quit it: not this session")
        XCTAssertTrue(Keeper.shouldStart(after: quit, session: 8, now: t0.addingTimeInterval(3600)), "a new session starts it again")
        let install = Keeper.Quit(reason: .install, session: nil, at: t0)
        XCTAssertFalse(Keeper.shouldStart(after: install, session: 7, now: t0.addingTimeInterval(30)), "an installer is at work")
        XCTAssertTrue(Keeper.shouldStart(after: install, session: 7, now: t0.addingTimeInterval(300)), "an installer that never finished")
    }

    func testTheKeeperWaitsWhenSourdineKeepsFallingOver() {
        XCTAssertEqual(Keeper.pause(after: [t0, t0.addingTimeInterval(10)], now: t0.addingTimeInterval(20)), 0)
        XCTAssertEqual(Keeper.pause(after: [t0, t0.addingTimeInterval(10), t0.addingTimeInterval(20)], now: t0.addingTimeInterval(25)), 300)
        XCTAssertEqual(Keeper.pause(after: [t0, t0.addingTimeInterval(10), t0.addingTimeInterval(20)], now: t0.addingTimeInterval(200)), 0)
    }

    func testAStopIsReportedOnlyWhenItWasntYou() throws {
        let alive = Keeper.Alive(pid: 9, session: 7, started: t0, beat: t0.addingTimeInterval(90))
        let forced = try XCTUnwrap(Keeper.stop(previous: alive, recorded: nil, session: 7))
        XCTAssertTrue(forced.forced)
        XCTAssertEqual(forced.at, t0.addingTimeInterval(90))
        XCTAssertNil(Keeper.stop(previous: alive, recorded: nil, session: 8), "logout or restart")
        XCTAssertNil(Keeper.stop(previous: nil, recorded: nil, session: 7), "quit normally")
        let signal = Keeper.Stop(at: t0, by: "zsh", byPath: "/bin/zsh", signal: 15, forced: false)
        XCTAssertEqual(Keeper.stop(previous: alive, recorded: signal, session: 7), signal, "the signal said who")
    }
}
