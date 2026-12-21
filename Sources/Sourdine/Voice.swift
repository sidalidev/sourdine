import CoreAudio
import SourdineAudio

/// Carries your voice from the real microphone to the driver's feed, only while an allowed app listens.
/// Starting a device can take a while, so everything here runs on its own queue.
final class Voice {
    private let queue = DispatchQueue(label: "dev.sidali.sourdine.voice", qos: .userInteractive)
    private var pump: UnsafeMutablePointer<SourdinePump>?
    private var microphone = HAL.none, feed = HAL.none
    private var microphoneProc: AudioDeviceIOProcID?, feedProc: AudioDeviceIOProcID?
    private var wanted: (microphone: AudioObjectID, feed: AudioObjectID)?

    /// Called on the voice queue when the microphone can't be opened.
    var onProblem: (String?) -> Void = { _ in }

    func carry(from microphone: AudioObjectID, to feed: AudioObjectID) {
        queue.async {
            if let wanted = self.wanted, wanted == (microphone, feed), self.pump != nil { return }
            self.wanted = (microphone, feed)
            self.close()
            self.open(microphone, feed)
        }
    }

    func stop() {
        queue.async {
            self.wanted = nil
            self.close()
        }
    }

    /// For quitting: returns once the microphone is closed.
    func stopNow() {
        queue.sync {
            wanted = nil
            close()
        }
    }

    private func open(_ microphone: AudioObjectID, _ feed: AudioObjectID) {
        guard microphone != HAL.none, feed != HAL.none else { return }
        // Small buffers: about 15 ms between your voice and the app that hears it.
        HAL.set(microphone, kAudioDevicePropertyBufferFrameSize, UInt32(256))
        HAL.set(feed, kAudioDevicePropertyBufferFrameSize, UInt32(256))
        let rate = HAL.double(microphone, kAudioDevicePropertyNominalSampleRate) ?? 48_000
        let inFrames = HAL.uint32(microphone, kAudioDevicePropertyBufferFrameSize) ?? 512
        let outFrames = HAL.uint32(feed, kAudioDevicePropertyBufferFrameSize) ?? 512
        guard let pump = sourdine_pump_create(rate, 48_000, sourdine_pump_target(rate, 48_000, inFrames, outFrames)) else { return }

        self.pump = pump
        self.microphone = microphone
        self.feed = feed
        var status = AudioDeviceCreateIOProcID(feed, sourdine_feed_proc, pump, &feedProc)
        if status == noErr { status = AudioDeviceStart(feed, feedProc) }
        if status == noErr { status = AudioDeviceCreateIOProcID(microphone, sourdine_microphone_proc, pump, &microphoneProc) }
        if status == noErr { status = AudioDeviceStart(microphone, microphoneProc) }
        if status != noErr {
            close()
            onProblem("The microphone could not be opened (\(status)).")
        } else {
            onProblem(nil)
        }
    }

    private func close() {
        if let microphoneProc {
            AudioDeviceStop(microphone, microphoneProc)
            AudioDeviceDestroyIOProcID(microphone, microphoneProc)
        }
        if let feedProc {
            AudioDeviceStop(feed, feedProc)
            AudioDeviceDestroyIOProcID(feed, feedProc)
        }
        microphoneProc = nil
        feedProc = nil
        if let pump { sourdine_pump_free(pump) }
        pump = nil
    }
}
