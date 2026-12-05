import XCTest
import KvotarCore
@testable import CodexAdapter

/// STEP_117 / REV-71 §3.2 — the Codex twin of the Claude split: `~/.codex/auth.json` being absent
/// is a fact about the user; `auth.json` being unreadable is a fact about our process, and only the
/// first may reach `DetectionStatus.classify` as "never set up".
final class CodexAuthFileReaderTests: XCTestCase {

    private var scratch: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("aptest-codexauth-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDown() {
        if let scratch {
            // Restore readability so the tree can be removed.
            let file = scratch.appendingPathComponent("auth.json")
            try? FileManager.default.setAttributes([.posixPermissions: 0o644],
                                                   ofItemAtPath: file.path)
            try? FileManager.default.removeItem(at: scratch)
        }
        scratch = nil
        super.tearDown()
    }

    func testAbsentFileReturnsNil() throws {
        let reader = CodexAuthFileReader(path: scratch.appendingPathComponent("auth.json"))
        XCTAssertNil(try reader.credential())
    }

    /// The file is there and we cannot open it — the descriptor-exhaustion / permissions shape.
    func testUnreadableFileThrowsCredentialUnreadable() throws {
        let file = scratch.appendingPathComponent("auth.json")
        try Data(#"{"tokens":{"access_token":"tok"}}"#.utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)

        let reader = CodexAuthFileReader(path: file)
        XCTAssertThrowsError(try reader.credential()) { error in
            guard case AccountAdapterError.credentialUnreadable = error else {
                return XCTFail("expected credentialUnreadable, got \(error)")
            }
        }
    }

    func testReadableFileDecodesTokenAndAccountId() throws {
        let file = scratch.appendingPathComponent("auth.json")
        try Data(#"{"tokens":{"access_token":"tok","account_id":"acct"}}"#.utf8).write(to: file)

        let credential = try CodexAuthFileReader(path: file).credential()
        XCTAssertEqual(credential?.accessToken, "tok")
        XCTAssertEqual(credential?.accountId, "acct")
    }

    // MARK: The sign-in file's state (decision record 0006)

    func testStateTellsAbsentUnreadableMalformedAndPresentApart() throws {
        let file = scratch.appendingPathComponent("auth.json")
        let reader = CodexAuthFileReader(path: file)
        XCTAssertEqual(reader.signInFile(), .absent)

        try Data(#"{"tokens":{"access_token":"tok","account_id":"acct"}}"#.utf8).write(to: file)
        guard case .present(workspaceId: "acct") = reader.signInFile().status else {
            return XCTFail("expected present, got \(reader.signInFile().status)")
        }

        try Data("not json".utf8).write(to: file)
        XCTAssertEqual(reader.signInFile().status, .malformed)
        try Data(#"{"tokens":{"account_id":"acct"}}"#.utf8).write(to: file)
        XCTAssertEqual(reader.signInFile().status, .malformed)

        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
        XCTAssertEqual(reader.signInFile(), .unreadable)
    }

    /// A file that is there and makes no sense is not "never set up".
    func testMalformedFileThrowsInsteadOfReadingAsAbsent() throws {
        let file = scratch.appendingPathComponent("auth.json")
        try Data("not json".utf8).write(to: file)
        XCTAssertThrowsError(try CodexAuthFileReader(path: file).credential()) { error in
            guard case AccountAdapterError.credentialUnreadable = error else {
                return XCTFail("expected credentialUnreadable, got \(error)")
            }
        }
    }

    /// A valid file that holds no ChatGPT sign-in still means "not there", as before.
    func testFileWithoutTokensHasNoCredential() throws {
        let file = scratch.appendingPathComponent("auth.json")
        try Data(#"{"OPENAI_API_KEY":"k","tokens":null}"#.utf8).write(to: file)
        let reader = CodexAuthFileReader(path: file)
        XCTAssertNil(try reader.credential())
        XCTAssertEqual(reader.signInFile().status, .present(workspaceId: nil))
    }

    /// The fingerprint is a hash of the bytes: a replacement that keeps the size and the
    /// modification time is still seen.
    func testSameSizeSameTimeFileReplacementIsDetected() throws {
        let file = scratch.appendingPathComponent("auth.json")
        let reader = CodexAuthFileReader(path: file)
        let stamp = Date(timeIntervalSince1970: 1_800_000_000)

        try Data(#"{"tokens":{"access_token":"tok-a","account_id":"acct"}}"#.utf8).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: stamp], ofItemAtPath: file.path)
        let first = reader.signInFile()

        try Data(#"{"tokens":{"access_token":"tok-b","account_id":"acct"}}"#.utf8).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: stamp], ofItemAtPath: file.path)
        let second = reader.signInFile()

        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        XCTAssertEqual(attributes[.modificationDate] as? Date, stamp)
        XCTAssertEqual(first.status, second.status)
        XCTAssertNotEqual(first.fingerprint, second.fingerprint)

        // And the same bytes give the same fingerprint.
        XCTAssertEqual(reader.signInFile().fingerprint, second.fingerprint)
    }
}
