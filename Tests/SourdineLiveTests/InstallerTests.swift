import XCTest
@testable import Sourdine

/// The installation script, for real, in a folder of its own and without the administrator.
/// Needs a signed build (scripts/build.sh); skipped otherwise.
final class InstallerTests: XCTestCase {
    private var place = DriverInstaller.Place()
    private var root: URL!
    private var driver: URL!

    override func setUpWithError() throws {
        let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        driver = project.appendingPathComponent("build/Sourdine.app/Contents/Resources/Sourdine.driver")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: driver.path), "run scripts/build.sh first")
        // Spaces and quotes on purpose: people keep apps in strange places.
        root = FileManager.default.temporaryDirectory.appendingPathComponent("it's a \"test\" \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("workshop"), withIntermediateDirectories: true)
        place.folder = root.appendingPathComponent("HAL").path
        place.workshop = root.appendingPathComponent("workshop").path
        place.owner = "\(getuid()):\(getgid())"
        place.restart = "/usr/bin/true"
    }

    override func tearDown() { if let root { try? FileManager.default.removeItem(at: root) } }

    private var installed: String { place.folder + "/Sourdine.driver" }

    func testTheSignedDriverIsPutInPlaceAndReplacesAnOlderOne() async throws {
        for _ in 0..<2 {
            let result = await DriverInstaller.run(DriverInstaller.installation(of: driver.path, in: place), prompt: "", asAdministrator: false)
            guard case .done = result else { return XCTFail("\(result)") }
            XCTAssertTrue(FileManager.default.contentsEqual(atPath: driver.path, andPath: installed))
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: place.workshop), [], "nothing left behind")
    }

    func testADriverChangedOnTheWayIsRefused() async throws {
        let copy = root.appendingPathComponent("Sourdine.driver")
        try FileManager.default.copyItem(at: driver, to: copy)
        let binary = copy.appendingPathComponent("Contents/MacOS/Sourdine")
        var bytes = try Data(contentsOf: binary)
        bytes[bytes.count / 2] ^= 1
        try bytes.write(to: binary)
        let result = await DriverInstaller.run(DriverInstaller.installation(of: copy.path, in: place), prompt: "", asAdministrator: false)
        guard case .failed = result else { return XCTFail("\(result)") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: installed))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: place.workshop), [])
    }

    func testADriverSignedBySomeoneElseIsRefused() async throws {
        let copy = root.appendingPathComponent("Sourdine.driver")
        try FileManager.default.copyItem(at: driver, to: copy)
        let sign = Process()
        sign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        sign.arguments = ["--force", "-s", "-", copy.path]
        sign.standardError = FileHandle.nullDevice
        try sign.run()
        sign.waitUntilExit()
        let result = await DriverInstaller.run(DriverInstaller.installation(of: copy.path, in: place), prompt: "", asAdministrator: false)
        guard case .failed = result else { return XCTFail("\(result)") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: installed))
    }
}
