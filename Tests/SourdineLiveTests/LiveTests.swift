import CoreAudio
import CryptoKit
import SourdineCore
import XCTest
@testable import Sourdine

/// The guard against real listeners, on this Mac's own microphone. No sound is kept: only counts.
/// Skipped unless SOURDINE_LIVE=1, because it takes the microphone for a minute.
final class LiveTests: XCTestCase {
    private var guardian: Guard!
    private var folder: URL!
    private var state = Guard.Snapshot()
    private var listeners: [Listening] = []

    /// A FakeListener process, and what it received.
    private final class Listening {
        let process = Process()
        private let pipe = Pipe()
        private var text = ""
        private let lock = NSLock()

        init(_ way: String, _ seconds: Double) throws {
            process.executableURL = Bundle(for: LiveTests.self).bundleURL.deletingLastPathComponent().appendingPathComponent("FakeListener")
            process.arguments = [way, "\(seconds)"]
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
                guard let self else { return }
                let new = String(decoding: handle.availableData, as: UTF8.self)
                self.lock.lock(); self.text += new; self.lock.unlock()
            }
            try process.run()
        }

        var lines: [(time: Double, samples: Int, loudest: Double)] {
            lock.lock(); defer { lock.unlock() }
            return text.split(separator: "\n").compactMap { line in
                let parts = line.split(separator: " ").compactMap { Double($0) }
                return parts.count == 3 ? (parts[0], Int(parts[1]), parts[2]) : nil
            }
        }

        var samples: Int { lines.reduce(0) { $0 + $1.samples } }
        func stop() { process.terminate(); process.waitUntilExit() }
    }

    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SOURDINE_LIVE"] == "1", "needs a real microphone")
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("sourdine-live-\(UUID().uuidString)")
        guardian = Guard(store: Store(folder: folder, sealKey: SymmetricKey(size: .bits256)))
        guardian.onChange = { [weak self] in self?.state = $0 }
        guardian.start()
        wait(1)
    }

    override func tearDown() {
        listeners.forEach { $0.stop() }
        guardian?.stop()
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    private func wait(_ seconds: Double) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

    private func listen(_ way: String, _ seconds: Double = 30) throws -> Listening {
        let l = try Listening(way, seconds)
        listeners.append(l)
        return l
    }

    private func ask(for l: Listening) throws -> Guard.Row { try XCTUnwrap(state.asks.first { $0.pid == l.process.processIdentifier }, "no alert") }

    func testEveryWayOfListeningGetsNothingUntilYouChoose() throws {
        for way in ["direct", "capture", "engine", "call"] {
            let spy = try listen(way)
            wait(3)
            XCTAssertEqual(spy.samples, 0, "\(way): not a single sample")
            let ask = try ask(for: spy)
            XCTAssertFalse(ask.identity.trust.canBeRemembered)
            XCTAssertEqual(ask.hears, .silence)
            spy.stop()
            wait(0.7)
            XCTAssertTrue(state.listeners.isEmpty, "\(way): gone from the list")
            guardian.dismiss(ask.handle)
            wait(0.2)
        }
    }

    func testWhilePausedEveryWayHears() throws {
        // The control: the zeros above come from Sourdine, not from listeners that don't work.
        guardian.setGuarding(false)
        wait(0.5)
        for way in ["direct", "capture", "engine", "call"] {
            let app = try listen(way)
            wait(3)
            XCTAssertGreaterThan(app.samples, 24_000, way)
            app.stop()
            wait(0.5)
        }
        guardian.setGuarding(true)
        wait(0.5)
    }

    func testAllowThenMute() throws {
        let app = try listen("direct")
        wait(2)
        XCTAssertEqual(app.samples, 0)
        let ask = try ask(for: app)
        guardian.decide(ask.handle, .allow, remember: true)
        wait(2)
        let heard = app.samples
        XCTAssertGreaterThan(heard, 48_000, "the microphone is back")
        XCTAssertEqual(state.listeners.first?.hears, .voice)
        XCTAssertTrue(state.asks.isEmpty)
        XCTAssertTrue(state.rules.isEmpty, "an unsigned program is never remembered")
        guardian.decide(ask.handle, .mute, remember: true)
        wait(1)
        let after = app.samples
        wait(2)
        XCTAssertEqual(app.samples, after, "cut")
        XCTAssertEqual(state.listeners.first?.hears, .silence)
    }

    func testTheMicrophoneComesBackForEveryoneWhenTheSpyLeaves() throws {
        let app = try listen("direct")
        wait(1.5)
        guardian.decide(try ask(for: app).handle, .allow, remember: true)
        wait(1.5)
        let spy = try listen("capture")
        wait(2)
        XCTAssertEqual(spy.samples, 0)
        XCTAssertEqual(state.listeners.first { $0.pid == app.process.processIdentifier }?.silencedByAnother, true, "said in the panel")
        let quiet = app.samples
        spy.stop()
        wait(2)
        XCTAssertGreaterThan(app.samples, quiet + 24_000, "the allowed app hears again by itself")
    }

    func testAMutedAppThatStopsWantingTheMicrophoneIsForgotten() throws {
        // Still running after it stopped listening: only the probe can tell.
        let spy = try listen("direct", 6)
        wait(2)
        guardian.decide(try ask(for: spy).handle, .mute, remember: true)
        wait(1)
        XCTAssertEqual(state.listeners.count, 1)
        wait(20)
        XCTAssertTrue(state.listeners.isEmpty)
        XCTAssertEqual(spy.samples, 0, "not a sample during the probes either")
        XCTAssertEqual(state.visits.first?.end == nil, false)
    }

    func testPausingGivesTheMicrophoneBack() throws {
        let app = try listen("direct")
        wait(1.5)
        XCTAssertEqual(app.samples, 0)
        guardian.setGuarding(false)
        wait(1.5)
        XCTAssertGreaterThan(app.samples, 24_000)
        XCTAssertEqual(state.listeners.first?.hears, .voice)
        XCTAssertTrue(state.asks.isEmpty)
        guardian.setGuarding(true)
        wait(1)
    }
}
