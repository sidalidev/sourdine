import CoreAudio
import Foundation

/// Small, typed access to Core Audio's objects and their properties.
enum HAL {
    static let system = AudioObjectID(kAudioObjectSystemObject)
    static let none = AudioObjectID(kAudioObjectUnknown)

    static func address(_ selector: AudioObjectPropertySelector,
                        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func objects(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [AudioObjectID] {
        var a = address(selector, scope), size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        var list = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(object, &a, 0, nil, &size, &list) == noErr else { return [] }
        return Array(list.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    static func uint32(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                       _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> UInt32? {
        var a = address(selector, scope), value: UInt32 = 0, size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(object, &a, 0, nil, &size, &value) == noErr ? value : nil
    }

    static func double(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> Double? {
        var a = address(selector), value = 0.0, size = UInt32(MemoryLayout<Float64>.size)
        return AudioObjectGetPropertyData(object, &a, 0, nil, &size, &value) == noErr ? value : nil
    }

    static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var a = address(selector), value: Unmanaged<CFString>?, size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(object, &a, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }

    @discardableResult
    static func set<T: BitwiseCopyable>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ value: T) -> OSStatus {
        var a = address(selector), v = value
        return AudioObjectSetPropertyData(object, &a, 0, nil, UInt32(MemoryLayout<T>.size), &v)
    }

    // MARK: Devices

    static func device(uid: String) -> AudioObjectID {
        var a = address(kAudioHardwarePropertyTranslateUIDToDevice), device = none
        var name = uid as CFString, size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = withUnsafeMutablePointer(to: &name) {
            AudioObjectGetPropertyData(system, &a, UInt32(MemoryLayout<CFString>.size), $0, &size, &device)
        }
        return status == noErr ? device : none
    }

    static func uid(_ device: AudioObjectID) -> String { string(device, kAudioDevicePropertyDeviceUID) ?? "" }
    static func name(_ device: AudioObjectID) -> String { string(device, kAudioObjectPropertyName) ?? "Microphone" }

    static func hasStreams(_ device: AudioObjectID, _ scope: AudioObjectPropertyScope) -> Bool {
        !objects(device, kAudioDevicePropertyStreams, scope).isEmpty
    }

    /// Something with a real microphone: built in, USB, Bluetooth, a phone. Not a virtual device.
    static func isRealMicrophone(_ device: AudioObjectID) -> Bool {
        guard hasStreams(device, kAudioObjectPropertyScopeInput) else { return false }
        switch uint32(device, kAudioDevicePropertyTransportType) {
        case kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeAggregate, kAudioDeviceTransportTypeAutoAggregate: return false
        default: return true
        }
    }

    static var defaultInput: AudioObjectID { uint32(system, kAudioHardwarePropertyDefaultInputDevice) ?? none }

    // MARK: Processes that use sound

    static var processes: [AudioObjectID] { objects(system, kAudioHardwarePropertyProcessObjectList) }

    static func pid(_ process: AudioObjectID) -> pid_t { pid_t(bitPattern: uint32(process, kAudioProcessPropertyPID) ?? 0) }

    /// The devices this process is listening to at this moment. Empty when it isn't listening.
    static func inputs(_ process: AudioObjectID) -> [AudioObjectID] {
        objects(process, kAudioProcessPropertyDevices, kAudioObjectPropertyScopeInput)
    }
}

/// A Core Audio notification that stops when it is released.
final class Watch {
    private let object: AudioObjectID
    private var address: AudioObjectPropertyAddress
    private let queue: DispatchQueue
    private let block: AudioObjectPropertyListenerBlock

    init(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
         _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, on queue: DispatchQueue, _ action: @escaping () -> Void) {
        self.object = object
        address = HAL.address(selector, scope)
        self.queue = queue
        block = { _, _ in action() }
        AudioObjectAddPropertyListenerBlock(object, &address, queue, block)
    }

    deinit { AudioObjectRemovePropertyListenerBlock(object, &address, queue, block) }
}
