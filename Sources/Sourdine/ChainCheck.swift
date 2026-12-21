import CoreAudio
import SourdineAudio
import SourdineCore

/// Before the Sourdine microphone becomes the one of your Mac, it has to prove itself: Sourdine plays
/// a tone into it and listens like any other app, allowed, then muted, then jammed. Nobody hears the
/// tone: it never reaches a speaker. The real microphone stays closed.
final class ChainCheck {
    private let queue: DispatchQueue
    private let driver: DriverLink
    /// Tells the driver what this very process may hear.
    private let tell: (Choice) -> Void
    private let done: (String?) -> Void
    private var check: OpaquePointer?
    private var microphone = HAL.none
    private var feedProc: AudioDeviceIOProcID?, microphoneProc: AudioDeviceIOProcID?

    init(_ driver: DriverLink, on queue: DispatchQueue, tell: @escaping (Choice) -> Void, done: @escaping (String?) -> Void) {
        self.driver = driver
        self.queue = queue
        self.tell = tell
        self.done = done
    }

    func start() {
        tell(.allow)
        waitForTheMicrophone(tries: 25)
    }

    private func waitForTheMicrophone(tries: Int) {
        microphone = driver.microphone
        if microphone != HAL.none { return run() }
        if tries == 0 { return finish("it doesn't answer") }
        queue.asyncAfter(deadline: .now() + 0.2) { self.waitForTheMicrophone(tries: tries - 1) }
    }

    private func run() {
        guard let check = sourdine_check_create() else { return finish("there is no memory left") }
        self.check = check
        let context = UnsafeMutableRawPointer(check)
        var status = AudioDeviceCreateIOProcID(driver.feed, sourdine_check_feed_proc, context, &feedProc)
        if status == noErr { status = AudioDeviceStart(driver.feed, feedProc) }
        if status == noErr { status = AudioDeviceCreateIOProcID(microphone, sourdine_check_microphone_proc, context, &microphoneProc) }
        if status == noErr { status = AudioDeviceStart(microphone, microphoneProc) }
        guard status == noErr else { return finish("macOS refused to open it (\(status))") }

        // Each time: change what we may hear, let it settle, then measure for a third of a second.
        measure(after: 0.5) { allowed in
            self.tell(.mute)
            self.measure(after: 0.15) { muted in
                self.tell(.jam)
                self.measure(after: 0.15) { jammed in
                    guard let allowed, let muted, let jammed else { return self.finish("no sound comes out") }
                    self.finish(ChainVerdict.problem(allowed: allowed, muted: muted, jammed: jammed, level: SOURDINE_CHECK_LEVEL))
                }
            }
        }
    }

    private func measure(after settle: Double, _ next: @escaping (ChainVerdict.Heard?) -> Void) {
        queue.asyncAfter(deadline: .now() + settle) {
            guard let check = self.check else { return next(nil) }
            let from = Int(sourdine_check_count(check))
            self.queue.asyncAfter(deadline: .now() + 0.35) {
                let to = Int(sourdine_check_count(check))
                guard to - from >= 4800 else { return next(nil) }
                let samples = Array(UnsafeBufferPointer(start: sourdine_check_samples(check) + from, count: to - from))
                next(ChainVerdict.Heard(samples, tone: SOURDINE_CHECK_TONE))
            }
        }
    }

    private func finish(_ problem: String?) {
        if let microphoneProc {
            AudioDeviceStop(microphone, microphoneProc)
            AudioDeviceDestroyIOProcID(microphone, microphoneProc)
        }
        if let feedProc {
            AudioDeviceStop(driver.feed, feedProc)
            AudioDeviceDestroyIOProcID(driver.feed, feedProc)
        }
        microphoneProc = nil
        feedProc = nil
        if let check { sourdine_check_free(check) }
        check = nil
        done(problem)
    }
}
