import CoreAudio
import SourdineCore
import XCTest

/// Loads the driver the way Core Audio does: from its bundle, through its Info.plist.
/// Needs scripts/build.sh first; skipped otherwise.
final class BundleTests: XCTestCase {
    func testTheBuiltDriverLoadsLikeAPlugIn() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let bundle = root.appendingPathComponent("build/Sourdine.app/Contents/Resources/Sourdine.driver")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: bundle.path), "run scripts/build.sh first")
        let type = CFUUIDCreateFromString(nil, "443ABAB8-E7B3-491A-B985-BEB9187030DB" as CFString)
        let plugin = try XCTUnwrap(CFPlugInCreate(nil, bundle as CFURL))
        let factories = try XCTUnwrap(CFPlugInFindFactoriesForPlugInTypeInPlugIn(type, plugin) as? [CFUUID])
        XCTAssertEqual(factories.count, 1)
        let instance = try XCTUnwrap(CFPlugInInstanceCreate(nil, factories[0], type))
        let unknown = instance.assumingMemoryBound(to: UnsafeMutablePointer<IUnknownVTbl>.self)
        var driver: UnsafeMutableRawPointer?
        let wanted = CFUUIDGetUUIDBytes(CFUUIDCreateFromString(nil, "EEA5773D-CC43-49F1-8E00-8F96E7D23B17" as CFString))
        XCTAssertEqual(unknown.pointee.pointee.QueryInterface(instance, wanted, &driver), 0)
        XCTAssertNotNil(driver)
        let nothing = CFUUIDGetUUIDBytes(CFUUIDCreate(nil))
        XCTAssertNotEqual(unknown.pointee.pointee.QueryInterface(instance, nothing, &driver), 0)
    }

    /// The keeper's launch agent points at a program that is really in the app.
    func testTheKeeperIsInTheApp() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let app = root.appendingPathComponent("build/Sourdine.app")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: app.path), "run scripts/build.sh first")
        let plist = app.appendingPathComponent("Contents/Library/LaunchAgents/\(Keeper.label).plist")
        let agent = try XCTUnwrap(NSDictionary(contentsOf: plist) as? [String: Any])
        XCTAssertEqual(agent["Label"] as? String, Keeper.label)
        XCTAssertEqual(agent["AssociatedBundleIdentifiers"] as? [String], [Keeper.bundleIdentifier])
        let program = try XCTUnwrap(agent["BundleProgram"] as? String)
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: app.appendingPathComponent(program).path))
        let keepAlive = try XCTUnwrap(agent["KeepAlive"] as? [String: Bool])
        XCTAssertEqual(keepAlive["SuccessfulExit"], false, "brought back when stopped, not after leaving on purpose")
    }
}
