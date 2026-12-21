import CryptoKit
import Foundation
import XCTest
@testable import SourdineCore

final class UpdateCheckTests: XCTestCase {
    /// A tiny fake Sourdine.app 9.9.9, zipped with ditto and signed with the release key.
    private var fixtureZip: URL { Bundle.module.url(forResource: "Fixtures/Sourdine-9.9.9", withExtension: "zip")! }
    private var fixtureSig: String {
        try! String(contentsOf: Bundle.module.url(forResource: "Fixtures/Sourdine-9.9.9.zip", withExtension: "sig")!, encoding: .utf8)
    }

    private func workFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("sourdine-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testReleaseSignatureIsAccepted() throws {
        let data = try Data(contentsOf: fixtureZip)
        XCTAssertTrue(UpdateCheck.verifySignature(of: data, signatureBase64: fixtureSig))
    }

    func testTamperedZipIsRejected() throws {
        var data = try Data(contentsOf: fixtureZip)
        data[data.count / 2] ^= 0x01
        XCTAssertFalse(UpdateCheck.verifySignature(of: data, signatureBase64: fixtureSig))
    }

    func testTamperedOrForeignSignatureIsRejected() throws {
        let data = try Data(contentsOf: fixtureZip)
        var sig = Data(base64Encoded: fixtureSig.trimmingCharacters(in: .whitespacesAndNewlines))!
        sig[0] ^= 0x80
        XCTAssertFalse(UpdateCheck.verifySignature(of: data, signatureBase64: sig.base64EncodedString()))
        XCTAssertFalse(UpdateCheck.verifySignature(of: data, signatureBase64: "not base64"))
        let other = Curve25519.Signing.PrivateKey()
        let foreign = try other.signature(for: data).base64EncodedString()
        XCTAssertFalse(UpdateCheck.verifySignature(of: data, signatureBase64: foreign))
        XCTAssertTrue(UpdateCheck.verifySignature(of: data, signatureBase64: foreign,
                                                  publicKeyBase64: other.publicKey.rawRepresentation.base64EncodedString()))
    }

    func testDownloadedUpdateIsCheckedEndToEnd() throws {
        let app = try UpdateCheck.checkDownloaded(zip: fixtureZip, signature: fixtureSig, expectedVersion: "9.9.9", workFolder: try workFolder())
        XCTAssertEqual(app.lastPathComponent, "Sourdine.app")
        XCTAssertThrowsError(try UpdateCheck.checkDownloaded(zip: fixtureZip, signature: fixtureSig, expectedVersion: "9.9.8", workFolder: try workFolder())) {
            XCTAssertEqual($0 as? UpdateCheck.Failure, .wrongApp)
        }
    }

    func testTamperedFileIsRefusedBeforeUnpacking() throws {
        let work = try workFolder()
        var data = try Data(contentsOf: fixtureZip)
        data[data.count - 10] ^= 0xFF
        let bad = work.appendingPathComponent("bad.zip")
        try data.write(to: bad)
        XCTAssertThrowsError(try UpdateCheck.checkDownloaded(zip: bad, signature: fixtureSig, expectedVersion: "9.9.9", workFolder: work)) {
            XCTAssertEqual($0 as? UpdateCheck.Failure, .badSignature)
        }
    }

    func testSymlinkEscapingTheAppIsRefused() throws {
        let work = try workFolder()
        let app = try UpdateCheck.unpack(zip: fixtureZip, into: work)
        XCTAssertNoThrow(try UpdateCheck.validate(app: app, expectedVersion: "9.9.9"))
        try FileManager.default.createSymbolicLink(atPath: app.appendingPathComponent("Contents/Resources").path,
                                                   withDestinationPath: "../../..")
        XCTAssertThrowsError(try UpdateCheck.validate(app: app, expectedVersion: "9.9.9"))
        try FileManager.default.removeItem(at: app.appendingPathComponent("Contents/Resources"))
        try FileManager.default.createSymbolicLink(atPath: app.appendingPathComponent("Contents/Link").path, withDestinationPath: "/etc")
        XCTAssertThrowsError(try UpdateCheck.validate(app: app, expectedVersion: "9.9.9"))
        try FileManager.default.removeItem(at: app.appendingPathComponent("Contents/Link"))
        try FileManager.default.createSymbolicLink(atPath: app.appendingPathComponent("Contents/Inside").path, withDestinationPath: "MacOS/Sourdine")
        XCTAssertNoThrow(try UpdateCheck.validate(app: app, expectedVersion: "9.9.9"))
    }

    func testVersions() {
        XCTAssertTrue(UpdateCheck.isNewer("v0.2.0", than: "0.1.0"))
        XCTAssertTrue(UpdateCheck.isNewer("0.10.0", than: "0.9.9"))
        XCTAssertTrue(UpdateCheck.isNewer("1.0", than: "0.99.99"))
        XCTAssertFalse(UpdateCheck.isNewer("0.1.0", than: "0.1.0"))
        XCTAssertFalse(UpdateCheck.isNewer("v0.1", than: "0.1.0"))
        XCTAssertFalse(UpdateCheck.isNewer("0.0.9", than: "0.1.0"))
        XCTAssertFalse(UpdateCheck.isNewer("", than: "0.1.0"))
    }

    func testLatestReleaseParsingKeepsGitHubHostsOnly() {
        func json(_ host: String) -> Data {
            Data("""
            {"tag_name":"v0.2.0","draft":false,"prerelease":false,"assets":[
             {"name":"Sourdine-0.2.0.zip","browser_download_url":"https://\(host)/sidalidev/sourdine/releases/download/v0.2.0/Sourdine-0.2.0.zip"},
             {"name":"Sourdine-0.2.0.zip.sig","browser_download_url":"https://\(host)/sidalidev/sourdine/releases/download/v0.2.0/Sourdine-0.2.0.zip.sig"}]}
            """.utf8)
        }
        let release = UpdateCheck.parseLatest(json("github.com"))
        XCTAssertEqual(release?.version, "0.2.0")
        XCTAssertNil(UpdateCheck.parseLatest(json("evil.example")))
        XCTAssertFalse(UpdateCheck.isAllowedDownload(URL(string: "http://github.com/x.zip")!))
        XCTAssertTrue(UpdateCheck.isAllowedDownload(URL(string: "https://release-assets.githubusercontent.com/x")!))
        XCTAssertTrue(UpdateCheck.isAllowedDownload(URL(string: "https://objects.githubusercontent.com/x")!))
    }
}
