import CoreAudio
import SourdineAudio
import SourdineCore
import SourdineDriver
import XCTest

/// Plays the part of Core Audio's server: loads the driver, adds listeners, runs sound cycles.
final class DriverTests: XCTestCase {
    private static var host = AudioServerPlugInHostInterface(
        PropertiesChanged: { _, _, count, addresses in
            for i in 0..<Int(count) where addresses[i].mSelector == kAudioPlugInPropertyDeviceList { DriverTests.deviceListChanges += 1 }
            return noErr
        },
        CopyFromStorage: { _, _, _ in noErr },
        WriteToStorage: { _, _, _ in noErr },
        DeleteFromStorage: { _, _ in noErr },
        RequestDeviceConfigurationChange: { _, _, _, _ in noErr }
    )
    nonisolated(unsafe) private static var deviceListChanges = 0

    private let microphone = AudioObjectID(2), microphoneStream = AudioObjectID(3), feed = AudioObjectID(4), feedStream = AudioObjectID(5)
    private let app: pid_t = 100, brave: pid_t = 200, spy: pid_t = 300, jammed: pid_t = 400
    private var ref: AudioServerPlugInDriverRef!
    private var driver: AudioServerPlugInDriverInterface { ref.pointee!.pointee }

    override func setUpWithError() throws {
        let type = CFUUIDCreateFromString(nil, "443ABAB8-E7B3-491A-B985-BEB9187030DB" as CFString)
        let raw = try XCTUnwrap(SourdineDriverCreate(nil, type))
        ref = raw.assumingMemoryBound(to: UnsafeMutablePointer<AudioServerPlugInDriverInterface>?.self)
        SourdineDriverSetControllerCheckForTests { DarwinBoolean($0 == 100) }
        XCTAssertEqual(driver.Initialize(ref, withUnsafePointer(to: &Self.host) { $0 }), noErr)
    }

    override func tearDown() {
        for (id, device) in clients { remove(id, device) }
        _ = control(from: app, on: false, rules: [:])
        SourdineDriverSetControllerCheckForTests(nil)
    }

    // MARK: Helpers

    private var clients: [UInt32: AudioObjectID] = [:]

    private func info(_ id: UInt32, _ pid: pid_t) -> AudioServerPlugInClientInfo {
        AudioServerPlugInClientInfo(mClientID: id, mProcessID: pid, mIsNativeEndian: true, mBundleID: nil)
    }

    private func add(_ id: UInt32, pid: pid_t, to device: AudioObjectID, start: Bool = true) -> OSStatus {
        var i = info(id, pid)
        XCTAssertEqual(driver.AddDeviceClient(ref, device, &i), noErr)
        clients[id] = device
        return start ? driver.StartIO(ref, device, id) : noErr
    }

    private func remove(_ id: UInt32, _ device: AudioObjectID) {
        _ = driver.StopIO(ref, device, id)
        var i = info(id, 0)
        XCTAssertEqual(driver.RemoveDeviceClient(ref, device, &i), noErr)
        clients[id] = nil
    }

    @discardableResult
    private func control(from pid: pid_t, on: Bool, rules: [pid_t: Int]) -> OSStatus {
        let message = ["on": on, "rules": Dictionary(uniqueKeysWithValues: rules.map { ("\($0)", $1) })] as CFDictionary
        return control(from: pid, message)
    }

    private func control(from pid: pid_t, _ message: CFPropertyList) -> OSStatus {
        var address = AudioObjectPropertyAddress(mSelector: AudioObjectPropertySelector(kSourdinePropertyControl),
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
        var value = Unmanaged.passUnretained(message as AnyObject).toOpaque()
        return withExtendedLifetime(message) { driver.SetPropertyData(ref, feed, pid, &address, 0, nil, 8, &value) }
    }

    private func state() throws -> [String: Any] {
        var address = AudioObjectPropertyAddress(mSelector: AudioObjectPropertySelector(kSourdinePropertyControl),
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
        var out: Unmanaged<CFPropertyList>?
        var size: UInt32 = 0
        XCTAssertEqual(driver.GetPropertyData(ref, feed, 0, &address, 0, nil, 8, &size, &out), noErr)
        return try XCTUnwrap(out?.takeRetainedValue() as? [String: Any])
    }

    private func objects(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                         _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: 0)
        var list = [AudioObjectID](repeating: 0, count: 8), size: UInt32 = 0
        XCTAssertEqual(driver.GetPropertyData(ref, object, 0, &address, 0, nil, 32, &size, &list), noErr)
        return Array(list.prefix(Int(size) / 4))
    }

    /// The app speaks `value` for a while; returns what each listener hears during that time.
    private func speak(_ value: Float, at start: Int64 = 100_000, blocks: Int = 8, listeners: [UInt32]) -> [UInt32: [Float]] {
        var heard: [UInt32: [Float]] = [:]
        for b in 0..<blocks {
            var cycle = AudioServerPlugInIOCycleInfo()
            cycle.mOutputTime.mSampleTime = Float64(start + Int64(b * 256))
            cycle.mInputTime.mSampleTime = cycle.mOutputTime.mSampleTime
            var voice = [Float](repeating: value, count: 256)
            XCTAssertEqual(driver.DoIOOperation(ref, feed, feedStream, 1, AudioServerPlugInIOOperation.writeMix.rawValue, 256, &cycle, &voice, nil), noErr)
            for id in listeners {
                var out = [Float](repeating: 7, count: 256)
                XCTAssertEqual(driver.DoIOOperation(ref, microphone, microphoneStream, id, AudioServerPlugInIOOperation.readInput.rawValue, 256, &cycle, &out, nil), noErr)
                heard[id, default: []] += out
            }
        }
        return heard
    }

    // MARK: Tests

    func testThreeAppsListenAtOnceAndEachHearsItsOwnVersion() {
        XCTAssertEqual(control(from: app, on: true, rules: [brave: Int(kSourdineVoice), jammed: Int(kSourdineNoise)]), noErr)
        XCTAssertEqual(add(1, pid: app, to: feed), noErr)
        XCTAssertEqual(add(2, pid: brave, to: microphone), noErr)
        XCTAssertEqual(add(3, pid: spy, to: microphone), noErr)
        XCTAssertEqual(add(4, pid: jammed, to: microphone), noErr)
        let heard = speak(0.5, listeners: [2, 3, 4])
        XCTAssertTrue(heard[2]![512...].allSatisfy { $0 == 0.5 }, "the allowed app hears the voice")
        XCTAssertTrue(heard[3]!.allSatisfy { $0 == 0 }, "the unknown app hears nothing, from the first sample")
        XCTAssertTrue(heard[4]!.contains { $0 != 0 }, "the jammed app hears something")
        XCTAssertFalse(heard[4]!.contains { $0 == 0.5 }, "which is not the voice")
    }

    func testChangingOneAppLeavesTheOthersAlone() {
        control(from: app, on: true, rules: [brave: 1, spy: 1])
        XCTAssertEqual(add(1, pid: app, to: feed), noErr)
        _ = add(2, pid: brave, to: microphone)
        _ = add(3, pid: spy, to: microphone)
        _ = speak(0.5, listeners: [2, 3])
        control(from: app, on: true, rules: [brave: 1, spy: 0])
        let heard = speak(0.5, at: 102_048, listeners: [2, 3])
        XCTAssertTrue(heard[2]!.allSatisfy { $0 == 0.5 }, "not even a click for the app still allowed")
        XCTAssertTrue(heard[3]![480...].allSatisfy { $0 == 0 }, "cut within 10 ms")
    }

    func testARuleGivenBeforeTheAppListensAppliesFromTheStart() {
        control(from: app, on: true, rules: [brave: 1])
        _ = add(1, pid: app, to: feed)
        _ = add(2, pid: brave, to: microphone)
        XCTAssertTrue(speak(0.5, listeners: [2])[2]![512...].allSatisfy { $0 == 0.5 })
    }

    func testOnlyTheSourdineAppCanChangeTheRules() throws {
        control(from: app, on: true, rules: [:])
        XCTAssertNotEqual(control(from: spy, on: true, rules: [spy: 1]), noErr)
        XCTAssertNotEqual(control(from: 0, on: true, rules: [spy: 1]), noErr)
        _ = add(1, pid: app, to: feed)
        _ = add(3, pid: spy, to: microphone)
        XCTAssertTrue(speak(0.5, listeners: [3])[3]!.allSatisfy { $0 == 0 })
        XCTAssertEqual((try state()["listeners"] as? [[String: Any]])?.first?["mode"] as? Int, 0)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(try state()["refusals"] as? Int), 2, "and the attempts are counted")
    }

    func testOnlyTheSourdineAppCanSpeakIntoTheFeed() {
        control(from: app, on: true, rules: [:])
        XCTAssertNotEqual(add(9, pid: spy, to: feed), noErr)
        XCTAssertEqual(add(1, pid: app, to: feed), noErr)
    }

    func testTheMicrophoneOnlyExistsWhileTheAppIsThere() throws {
        XCTAssertEqual(objects(1, kAudioPlugInPropertyDeviceList), [feed])
        let before = Self.deviceListChanges
        control(from: app, on: true, rules: [brave: 1])
        XCTAssertEqual(objects(1, kAudioPlugInPropertyDeviceList), [feed, microphone])
        _ = add(1, pid: app, to: feed)
        _ = add(2, pid: brave, to: microphone)

        // The app crashed: no more news. The microphone goes away and nobody hears anything any more.
        SourdineDriverExpireHeartbeatForTests()
        XCTAssertEqual(objects(1, kAudioPlugInPropertyDeviceList), [feed])
        XCTAssertTrue(speak(0.5, listeners: [2])[2]![480...].allSatisfy { $0 == 0 })
        XCTAssertEqual(try state()["on"] as? Bool, false)
        let deadline = Date().addingTimeInterval(2)
        while Self.deviceListChanges < before + 2, Date() < deadline { usleep(10_000) }
        XCTAssertGreaterThanOrEqual(Self.deviceListChanges, before + 2, "macOS was told both times")
    }

    func testAbsurdMessagesAreRefusedOrIgnored() {
        XCTAssertNotEqual(control(from: app, "hello" as CFString), noErr)
        XCTAssertNotEqual(control(from: app, ["a", "b"] as CFArray), noErr)
        XCTAssertEqual(control(from: app, ["on": 1, "rules": ["x": 1, "-5": 1, "300": 9, "200": "voice"]] as CFDictionary), noErr)
        _ = add(3, pid: spy, to: microphone)
        XCTAssertTrue(speak(0.5, listeners: [3])[3]!.allSatisfy { $0 == 0 })
        var many: [String: Int] = [:]
        for i in 1...5000 { many["\(i)"] = 1 }
        XCTAssertEqual(control(from: app, ["on": true, "rules": many] as CFDictionary), noErr)
        XCTAssertTrue(speak(0.5, at: 200_000, listeners: [3])[3]!.allSatisfy { $0 == 0 })
    }

    func testMoreListenersThanExpectedHearSilence() {
        control(from: app, on: true, rules: [brave: 1])
        for i in 0..<300 { _ = add(UInt32(1000 + i), pid: brave, to: microphone) }
        let heard = speak(0.5, listeners: [1299, 4242])
        XCTAssertTrue(heard[1299]!.allSatisfy { $0 == 0 })
        XCTAssertTrue(heard[4242]!.allSatisfy { $0 == 0 }, "an id nobody announced")
    }

    func testEveryAnnouncedPropertyCanBeRead() {
        // What Core Audio asks for when it looks at a device, on each object.
        let device: [AudioObjectPropertySelector] = [
            kAudioObjectPropertyBaseClass, kAudioObjectPropertyClass, kAudioObjectPropertyOwner, kAudioObjectPropertyName,
            kAudioObjectPropertyManufacturer, kAudioObjectPropertyOwnedObjects, kAudioDevicePropertyDeviceUID, kAudioDevicePropertyModelUID,
            kAudioDevicePropertyTransportType, kAudioDevicePropertyRelatedDevices, kAudioDevicePropertyClockDomain,
            kAudioDevicePropertyDeviceIsAlive, kAudioDevicePropertyDeviceIsRunning, kAudioDevicePropertyDeviceCanBeDefaultDevice,
            kAudioDevicePropertyDeviceCanBeDefaultSystemDevice, kAudioDevicePropertyLatency, kAudioDevicePropertyStreams,
            kAudioObjectPropertyControlList, kAudioDevicePropertySafetyOffset, kAudioDevicePropertyNominalSampleRate,
            kAudioDevicePropertyAvailableNominalSampleRates, kAudioDevicePropertyIsHidden, kAudioDevicePropertyPreferredChannelsForStereo,
            kAudioDevicePropertyPreferredChannelLayout, kAudioDevicePropertyZeroTimeStampPeriod,
        ]
        let stream: [AudioObjectPropertySelector] = [
            kAudioObjectPropertyBaseClass, kAudioObjectPropertyClass, kAudioObjectPropertyOwner, kAudioStreamPropertyIsActive,
            kAudioStreamPropertyDirection, kAudioStreamPropertyTerminalType, kAudioStreamPropertyStartingChannel, kAudioStreamPropertyLatency,
            kAudioStreamPropertyVirtualFormat, kAudioStreamPropertyPhysicalFormat, kAudioStreamPropertyAvailableVirtualFormats,
            kAudioStreamPropertyAvailablePhysicalFormats,
        ]
        for (object, selectors) in [(microphone, device), (feed, device), (microphoneStream, stream), (feedStream, stream)] {
            for selector in selectors {
                var a = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
                XCTAssertTrue(driver.HasProperty(ref, object, 0, &a).boolValue)
                var size: UInt32 = 0, given: UInt32 = 0
                XCTAssertEqual(driver.GetPropertyDataSize(ref, object, 0, &a, 0, nil, &size), noErr)
                var buffer = [UInt8](repeating: 0, count: 512)
                XCTAssertEqual(driver.GetPropertyData(ref, object, 0, &a, 0, nil, size, &given, &buffer), noErr)
                XCTAssertEqual(size, given)
            }
        }
        XCTAssertEqual(objects(microphone, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput), [microphoneStream])
        XCTAssertEqual(objects(microphone, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput), [])
        XCTAssertEqual(objects(feed, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput), [])
    }

    func testTheClockRunsAt48kHz() {
        var a = (0.0, UInt64(0), UInt64(0)), b = a
        XCTAssertEqual(driver.GetZeroTimeStamp(ref, microphone, 1, &a.0, &a.1, &a.2), noErr)
        Thread.sleep(forTimeInterval: 0.8)
        XCTAssertEqual(driver.GetZeroTimeStamp(ref, feed, 1, &b.0, &b.1, &b.2), noErr)
        var base = mach_timebase_info_data_t()
        mach_timebase_info(&base)
        let seconds = Double(b.1 - a.1) * Double(base.numer) / Double(base.denom) / 1e9
        XCTAssertEqual((b.0 - a.0) / seconds, 48_000, accuracy: 0.5)
        XCTAssertEqual(a.0.truncatingRemainder(dividingBy: 16384), 0)
    }

    /// The check the app makes on every Mac before it trusts the driver, on the driver itself.
    func testTheDriverPassesTheCheckOfTheApp() {
        _ = control(from: app, on: true, rules: [:])
        XCTAssertEqual(add(1, pid: app, to: feed), noErr)
        _ = add(2, pid: app, to: microphone)
        var time: Int64 = 500_000, phase = 0.0
        func hear(_ mode: Int) -> ChainVerdict.Heard {
            control(from: app, on: true, rules: [app: mode])
            var heard: [Float] = []
            for block in 0..<80 {
                var cycle = AudioServerPlugInIOCycleInfo()
                cycle.mOutputTime.mSampleTime = Float64(time)
                cycle.mInputTime.mSampleTime = Float64(time)
                var tone = (0..<256).map { i in Float(0.1 * sin(phase + 2 * .pi * 1000 * Double(i) / 48_000)) }
                phase += 2 * .pi * 1000 * 256 / 48_000
                _ = driver.DoIOOperation(ref, feed, feedStream, 1, AudioServerPlugInIOOperation.writeMix.rawValue, 256, &cycle, &tone, nil)
                var out = [Float](repeating: 0, count: 256)
                _ = driver.DoIOOperation(ref, microphone, microphoneStream, 2, AudioServerPlugInIOOperation.readInput.rawValue, 256, &cycle, &out, nil)
                if block > 10 { heard += out }
                time += 256
            }
            return ChainVerdict.Heard(heard, tone: 1000)
        }
        let allowed = hear(1), muted = hear(0), jammed = hear(2)
        XCTAssertNil(ChainVerdict.problem(allowed: allowed, muted: muted, jammed: jammed, level: 0.1))
        // And the check does catch a driver that mixes things up.
        XCTAssertNotNil(ChainVerdict.problem(allowed: muted, muted: muted, jammed: jammed, level: 0.1))
        XCTAssertNotNil(ChainVerdict.problem(allowed: allowed, muted: allowed, jammed: jammed, level: 0.1))
        XCTAssertNotNil(ChainVerdict.problem(allowed: allowed, muted: muted, jammed: allowed, level: 0.1))
        XCTAssertNotNil(ChainVerdict.problem(allowed: allowed, muted: muted, jammed: muted, level: 0.1))
    }

    func testARealSignatureIsNeeded() {
        SourdineDriverSetControllerCheckForTests(nil)
        // This test process isn't the Sourdine app, and neither is launchd.
        XCTAssertNotEqual(control(from: getpid(), on: true, rules: [:]), noErr)
        XCTAssertNotEqual(control(from: 1, on: true, rules: [:]), noErr)
        SourdineDriverSetControllerCheckForTests { DarwinBoolean($0 == 100) }
    }
}
