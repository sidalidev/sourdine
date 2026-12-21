import AVFoundation
import CoreAudio
import Foundation

// A stand-in for a program that listens to you, to try Sourdine out:
//
//   swift run FakeListener direct 10     Core Audio, on the default microphone
//   swift run FakeListener real 10       Core Audio, on the built-in microphone, whatever the default is
//   swift run FakeListener capture 10    AVCaptureSession, like most recording apps
//   swift run FakeListener engine 10     AVAudioEngine
//   swift run FakeListener call 10       with echo cancellation, like calls and browsers
//
// It keeps no sound: twice a second it prints how many samples it received and how loud the loudest was.

setvbuf(stdout, nil, _IONBF, 0)
let arguments = CommandLine.arguments
let way = arguments.count > 1 ? arguments[1] : "direct"
let seconds = arguments.count > 2 ? Double(arguments[2]) ?? 10 : 10

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var samples = 0, loudest: Float = 0
    func add(_ data: UnsafePointer<Float>, _ count: Int, stride: Int = 1) {
        var top: Float = 0
        for i in Swift.stride(from: 0, to: count * stride, by: stride) { top = max(top, abs(data[i])) }
        lock.lock(); samples += count; loudest = max(loudest, top); lock.unlock()
    }
    func take() -> (Int, Float) {
        lock.lock(); defer { samples = 0; loudest = 0; lock.unlock() }
        return (samples, loudest)
    }
}
let counter = Counter()

final class Delegate: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput buffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        var length = 0
        var bytes: UnsafeMutablePointer<CChar>?
        guard let block = CMSampleBufferGetDataBuffer(buffer),
              CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length, dataPointerOut: &bytes) == noErr, let bytes else { return }
        bytes.withMemoryRebound(to: Float.self, capacity: length / 4) { counter.add($0, CMSampleBufferGetNumSamples(buffer), stride: max(1, length / 4 / max(1, CMSampleBufferGetNumSamples(buffer)))) }
    }
}

func uint32(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32 {
    var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: 0), value: UInt32 = 0, size: UInt32 = 4
    AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value)
    return value
}

func builtInMicrophone() -> AudioObjectID {
    var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: 0), size: UInt32 = 0
    AudioObjectGetPropertyDataSize(1, &address, 0, nil, &size)
    var devices = [AudioObjectID](repeating: 0, count: Int(size) / 4)
    AudioObjectGetPropertyData(1, &address, 0, nil, &size, &devices)
    return devices.first { device in
        var streams = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioObjectPropertyScopeInput, mElement: 0), bytes: UInt32 = 0
        AudioObjectGetPropertyDataSize(device, &streams, 0, nil, &bytes)
        return bytes > 0 && uint32(device, kAudioDevicePropertyTransportType) == kAudioDeviceTransportTypeBuiltIn
    } ?? 0
}

var kept: [Any] = []
switch way {
case "capture":
    let session = AVCaptureSession(), output = AVCaptureAudioDataOutput(), delegate = Delegate()
    guard let device = AVCaptureDevice.default(for: .audio), let input = try? AVCaptureDeviceInput(device: device) else { print("refused"); exit(1) }
    session.addInput(input)
    output.setSampleBufferDelegate(delegate, queue: DispatchQueue(label: "capture"))
    session.addOutput(output)
    session.startRunning()
    kept = [session, output, delegate]
case "engine", "call":
    let engine = AVAudioEngine()
    if way == "call" { do { try engine.inputNode.setVoiceProcessingEnabled(true) } catch { print("refused"); exit(1) } }
    let format = engine.inputNode.outputFormat(forBus: 0)
    guard format.sampleRate > 0, format.channelCount > 0 else { print("refused"); exit(1) }
    engine.inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
        if let data = buffer.floatChannelData?[0] { counter.add(data, Int(buffer.frameLength)) }
    }
    engine.prepare()
    do { try engine.start() } catch { print("refused"); exit(1) }
    kept = [engine]
default:
    let device = way == "real" ? builtInMicrophone() : AudioObjectID(uint32(1, kAudioHardwarePropertyDefaultInputDevice))
    var proc: AudioDeviceIOProcID?
    AudioDeviceCreateIOProcIDWithBlock(&proc, device, DispatchQueue(label: "io")) { _, input, _, _, _ in
        let buffer = input.pointee.mBuffers, channels = Int(max(1, buffer.mNumberChannels))
        if let data = buffer.mData { counter.add(data.assumingMemoryBound(to: Float.self), Int(buffer.mDataByteSize) / 4 / channels, stride: channels) }
    }
    if AudioDeviceStart(device, proc) != noErr { print("refused"); exit(1) }
}

let start = Date()
while Date().timeIntervalSince(start) < seconds {
    RunLoop.current.run(until: Date().addingTimeInterval(0.5))
    let (samples, loudest) = counter.take()
    print(String(format: "%.1f %d %.6f", Date().timeIntervalSince(start), samples, loudest))
}
