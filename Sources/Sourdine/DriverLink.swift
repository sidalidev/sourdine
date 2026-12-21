import CoreAudio
import SourdineCore
import SourdineAudio
import SourdineDriver

/// Talks to the Sourdine microphone (the driver) through one property of its hidden feed.
struct DriverLink {
    let feed: AudioObjectID

    /// nil when the driver isn't installed.
    init?() {
        let feed = HAL.device(uid: SOURDINE_FEED_UID)
        guard feed != HAL.none else { return nil }
        self.feed = feed
    }

    /// The microphone apps see. It only exists while the app keeps talking to the driver.
    var microphone: AudioObjectID { HAL.device(uid: SOURDINE_MICROPHONE_UID) }

    @discardableResult
    func send(on: Bool, hears: [pid_t: Choice]) -> OSStatus {
        var rules: [String: Int] = [:]
        for (pid, choice) in hears {
            switch choice {
            case .allow: rules["\(pid)"] = Int(kSourdineVoice)
            case .jam: rules["\(pid)"] = Int(kSourdineNoise)
            case .mute: rules["\(pid)"] = Int(kSourdineSilence)
            }
        }
        let message = ["on": on, "rules": rules] as CFDictionary
        var address = HAL.address(AudioObjectPropertySelector(kSourdinePropertyControl))
        var value = Unmanaged.passUnretained(message as CFPropertyList)
        return withExtendedLifetime(message) {
            AudioObjectSetPropertyData(feed, &address, 0, nil, UInt32(MemoryLayout<Unmanaged<CFPropertyList>>.size), &value)
        }
    }

    var state: [String: Any]? {
        var address = HAL.address(AudioObjectPropertySelector(kSourdinePropertyControl))
        var value: Unmanaged<CFPropertyList>?
        var size = UInt32(MemoryLayout<Unmanaged<CFPropertyList>?>.size)
        guard AudioObjectGetPropertyData(feed, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as? [String: Any]
    }

    var version: Int { state?["version"] as? Int ?? 0 }
}
