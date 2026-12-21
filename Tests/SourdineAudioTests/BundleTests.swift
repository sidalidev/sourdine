import CoreAudio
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
}
