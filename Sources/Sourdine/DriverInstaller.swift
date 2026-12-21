import Foundation
import SourdineDriver

/// Copies the driver to the one folder where macOS looks for them. macOS asks for your password.
enum DriverInstaller {
    enum Result: Sendable { case done, cancelled, failed(String) }

    /// Where it goes, and as whom. The tests use a folder of their own.
    struct Place {
        var folder = "/Library/Audio/Plug-Ins/HAL"
        /// Only the administrator can write here: nothing can be swapped between the check and the installation.
        var workshop = "/var/root"
        var owner = "root:wheel"
        var restart = "/usr/bin/killall coreaudiod"
    }

    static var bundled: String? { Bundle.main.path(forResource: "Sourdine", ofType: "driver") }
    static var isInstalled: Bool { FileManager.default.fileExists(atPath: Place().folder + "/Sourdine.driver") }

    static func install() async -> Result {
        guard let bundled else { return .failed("This copy of Sourdine has no microphone inside. Download it again.") }
        return await run(installation(of: bundled, in: Place()),
                         prompt: "Sourdine wants to add its microphone to this Mac. Sound stops for a second while macOS finds it.")
    }

    static func remove() async -> Result {
        let place = Place()
        return await run("set -e\n/bin/rm -rf \(quoted(place.folder + "/Sourdine.driver"))\n\(place.restart)",
                         prompt: "Sourdine wants to remove its microphone from this Mac.")
    }

    static func installation(of driver: String, in place: Place) -> String {
        let requirement = "anchor apple generic and identifier \"dev.sidali.sourdine.driver\" and certificate leaf[subject.OU] = \"\(SOURDINE_CONTROLLER_TEAM)\""
        let target = quoted(place.folder + "/Sourdine.driver")
        return """
        set -e
        T=$(/usr/bin/mktemp -d \(quoted(place.workshop + "/sourdine.XXXXXX")))
        trap '/bin/rm -rf "$T"' EXIT
        /usr/bin/ditto --noqtn \(quoted(driver)) "$T/Sourdine.driver"
        /usr/sbin/chown -R \(place.owner) "$T/Sourdine.driver"
        /bin/chmod -R go-w "$T/Sourdine.driver"
        /usr/bin/codesign --verify --strict -R=\(quoted(requirement)) "$T/Sourdine.driver"
        /bin/mkdir -p \(quoted(place.folder))
        /bin/rm -rf \(target)
        /bin/mv "$T/Sourdine.driver" \(target)
        \(place.restart)
        """
    }

    private static func quoted(_ path: String) -> String { "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    static func run(_ shell: String, prompt: String, asAdministrator: Bool = true) async -> Result {
        let text = shell.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let source = "do shell script \"\(text)\"" + (asAdministrator ? " with prompt \"\(prompt)\" with administrator privileges" : "")
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                process.arguments = ["-e", source]
                let errors = Pipe()
                process.standardError = errors
                process.standardOutput = FileHandle.nullDevice
                do { try process.run() } catch {
                    continuation.resume(returning: .failed("macOS could not ask for your password. \(error.localizedDescription)"))
                    return
                }
                let data = errors.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                let message = String(decoding: data, as: UTF8.self)
                if process.terminationStatus == 0 {
                    continuation.resume(returning: .done)
                } else if message.contains("-128") {
                    continuation.resume(returning: .cancelled)
                } else {
                    continuation.resume(returning: .failed("The microphone was not installed. \(message.trimmingCharacters(in: .whitespacesAndNewlines))"))
                }
            }
        }
    }
}
