import SourdineAudio
import XCTest

final class AudioTests: XCTestCase {
    // MARK: Timeline

    private func timeline() -> UnsafeMutablePointer<SourdineTimeline> {
        let t = UnsafeMutablePointer<SourdineTimeline>.allocate(capacity: 1)
        sourdine_timeline_reset(t)
        addTeardownBlock { t.deallocate() }
        return t
    }

    private func read(_ t: UnsafeMutablePointer<SourdineTimeline>, _ at: Int64, _ n: Int) -> [Float] {
        var out = [Float](repeating: 9, count: n)
        sourdine_timeline_read(t, at, &out, UInt32(n))
        return out
    }

    func testTimelineGivesBackWhatWasWrittenAtThatTime() {
        let t = timeline()
        sourdine_timeline_write(t, 1000, (0..<256).map { Float($0) + 1 }, 256)
        XCTAssertEqual(read(t, 1000, 256), (0..<256).map { Float($0) + 1 })
        XCTAssertEqual(read(t, 1100, 4), [101, 102, 103, 104])
    }

    func testTimelineIsSilentBeforeAndAfterTheVoice() {
        let t = timeline()
        sourdine_timeline_write(t, 1000, [Float](repeating: 1, count: 100), 100)
        XCTAssertEqual(read(t, 990, 20), [Float](repeating: 0, count: 10) + [Float](repeating: 1, count: 10))
        XCTAssertEqual(read(t, 1090, 20), [Float](repeating: 1, count: 10) + [Float](repeating: 0, count: 10))
    }

    func testAnOldVoiceNeverComesBackWhenTheRingWrapsAround() {
        let t = timeline()
        let ring = Int64(SOURDINE_TIMELINE_FRAMES)
        sourdine_timeline_write(t, 0, [Float](repeating: 1, count: 4096), 4096)
        // Same slots of the ring, one lap later: nobody spoke, so nothing is heard.
        XCTAssertEqual(read(t, ring, 4096), [Float](repeating: 0, count: 4096))
        // The feed stops, then starts again a while later: the gap is silent, not a replay.
        sourdine_timeline_write(t, 10_000, [Float](repeating: 2, count: 10), 10)
        XCTAssertEqual(read(t, 9_000, 1000), [Float](repeating: 0, count: 1000))
        sourdine_timeline_write(t, ring * 3, [Float](repeating: 3, count: 10), 10)
        XCTAssertEqual(read(t, ring * 3 - 4096, 4096), [Float](repeating: 0, count: 4096))
    }

    // MARK: Listener

    private func render(_ mode: Int, voice: Float = 0.5, blocks: Int, state: UnsafeMutablePointer<SourdineListener>) -> [Float] {
        var all: [Float] = []
        for _ in 0..<blocks {
            var block = [Float](repeating: voice, count: 512)
            sourdine_listener_render(state, Int32(mode), &block, 512)
            all += block
        }
        return all
    }

    private func listener() -> UnsafeMutablePointer<SourdineListener> {
        let l = UnsafeMutablePointer<SourdineListener>.allocate(capacity: 1)
        sourdine_listener_init(l, 42)
        addTeardownBlock { l.deallocate() }
        return l
    }

    func testSilenceIsExactlyZero() {
        XCTAssertTrue(render(Int(kSourdineSilence), blocks: 100, state: listener()).allSatisfy { $0 == 0 })
    }

    func testAnAllowedAppHearsTheVoiceUnchangedAfterAShortFade() {
        let out = render(Int(kSourdineVoice), blocks: 4, state: listener())
        XCTAssertEqual(out[0], 0.5 / 480, accuracy: 1e-5)
        XCTAssertTrue(out[512...].allSatisfy { $0 == 0.5 })
    }

    func testCuttingAnAppSilencesItWithin10Milliseconds() {
        let l = listener()
        _ = render(Int(kSourdineVoice), blocks: 4, state: l)
        let out = render(Int(kSourdineSilence), blocks: 2, state: l)
        XCTAssertTrue(out[480...].allSatisfy { $0 == 0 })
    }

    func testTheMurmurIsTheSameWhateverTheVoiceSays() {
        // Same seed, two very different voices: if a single bit of the voice went through, these would differ.
        let quiet = render(Int(kSourdineNoise), voice: 0, blocks: 200, state: listener())
        let loud = render(Int(kSourdineNoise), voice: 1, blocks: 200, state: listener())
        XCTAssertEqual(quiet, loud)
    }

    func testTheMurmurIsAudibleAndNeverClips() {
        let out = render(Int(kSourdineNoise), blocks: 1000, state: listener())
        let rms = (out.reduce(0) { $0 + Double($1 * $1) } / Double(out.count)).squareRoot()
        XCTAssertGreaterThan(rms, 0.01)
        XCTAssertLessThan(rms, 0.1)
        XCTAssertLessThan(out.map(abs).max()!, 0.6)
    }

    // MARK: Pump

    /// Runs a microphone and an output on two different clocks and returns the output.
    private func pump(microphone: Double, drift: Double, seconds: Double, tone: Double) -> (out: [Float], dropouts: UInt32) {
        let p = sourdine_pump_create(microphone, 48_000, sourdine_pump_target(microphone, 48_000, 256, 256))!
        defer { sourdine_pump_free(p) }
        let blockIn = 256, blockOut = 256
        var out: [Float] = []
        var sent = 0
        var nextIn = 0.0, nextOut = 0.0031
        let actual = microphone * (1 + drift)
        while nextOut < seconds {
            if nextIn <= nextOut {
                let block = (0..<blockIn).map { i in Float(0.5 * sin(2 * .pi * tone * Double(sent + i) / microphone)) }
                sourdine_pump_write(p, block, UInt32(blockIn))
                sent += blockIn
                nextIn += Double(blockIn) / actual
            } else {
                var block = [Float](repeating: 0, count: blockOut)
                sourdine_pump_read(p, &block, UInt32(blockOut))
                out += block
                nextOut += Double(blockOut) / 48_000
            }
        }
        return (out, sourdine_pump_dropouts(p))
    }

    /// Signal to everything-else ratio, in decibels, around the best-fitting pure tone.
    private func purity(_ x: ArraySlice<Float>, near tone: Double) -> Double {
        let s = x.map(Double.init), n = s.count
        var best = -Double.infinity
        for offset in stride(from: -0.3, through: 0.3, by: 0.002) {
            let w = 2 * Double.pi * (tone + offset) / 48_000
            var ss = 0.0, cc = 0.0, sc = 0.0, xs = 0.0, xc = 0.0, xx = 0.0
            for i in 0..<n {
                let a = sin(w * Double(i)), b = cos(w * Double(i))
                ss += a * a; cc += b * b; sc += a * b; xs += s[i] * a; xc += s[i] * b; xx += s[i] * s[i]
            }
            let d = ss * cc - sc * sc
            let p = (xs * cc - xc * sc) / d, q = (xc * ss - xs * sc) / d
            let fit = p * xs + q * xc
            best = max(best, 10 * log10(fit / max(xx - fit, 1e-12)))
        }
        return best
    }

    func testTheVoiceKeepsFlowingForTwoMinutesOnTwoClocks() {
        for drift in [-0.0003, 0, 0.0003] {
            let r = pump(microphone: 48_000, drift: drift, seconds: 120, tone: 440)
            XCTAssertEqual(r.dropouts, 0, "drift \(drift)")
            let firstSound = r.out.firstIndex { abs($0) > 0.01 } ?? .max
            XCTAssertLessThan(firstSound, 48_000 / 20, "sound within 50 ms")
        }
    }

    func testTheVoiceStaysCleanFromAnyMicrophone() {
        // MacBook, USB interface, studio interface, AirPods, old headset.
        for rate in [48_000.0, 44_100, 96_000, 24_000, 16_000] {
            let r = pump(microphone: rate, drift: 0.00005, seconds: 6, tone: 1000)
            XCTAssertEqual(r.dropouts, 0, "\(rate) Hz")
            let ratio = purity(r.out[(48_000 * 5)..<(48_000 * 5 + 9600)], near: 1000)
            XCTAssertGreaterThan(ratio, 50, "\(rate) Hz")
        }
    }

    func testAStalledMicrophoneBecomesSilenceNotNoise() {
        let p = sourdine_pump_create(48_000, 48_000, 256)!
        defer { sourdine_pump_free(p) }
        sourdine_pump_write(p, [Float](repeating: 0.5, count: 1024), 1024)
        var out = [Float](repeating: 0, count: 256)
        for _ in 0..<8 { sourdine_pump_read(p, &out, 256) }
        XCTAssertTrue(out.allSatisfy { $0 == 0 })
        XCTAssertEqual(sourdine_pump_dropouts(p), 1)
    }
}
