import XCTest
@testable import Listnr

/// The client against a real Readova server with demo data. Runs only with
/// `LISTNR_READOVA_URL` and `LISTNR_READOVA_TOKEN` set, see docs/TESTING.md.
/// It writes no position; `LiveReadovaUITests` does that through the app.
@MainActor
final class LiveReadovaTests: XCTestCase {
    private func client(token: String? = nil) throws -> ReadovaClient {
        let environment = ProcessInfo.processInfo.environment
        guard let url = environment["LISTNR_READOVA_URL"], !url.isEmpty,
              let own = environment["LISTNR_READOVA_TOKEN"], !own.isEmpty
        else { throw XCTSkip("no live server given") }
        return ReadovaClient(base: try XCTUnwrap(ReadovaClient.address(from: url)), token: token ?? own)
    }

    private func failure(_ body: () async throws -> Void) async -> ReadovaError? {
        do { try await body() } catch { return error as? ReadovaError }
        return nil
    }

    func testListAndETag() async throws {
        let client = try client()
        let first = try await client.list()
        XCTAssertTrue(first.books?.contains { $0.title == "Walden" && $0.position != nil } == true)
        XCTAssertLessThan(abs(try XCTUnwrap(first.now).timeIntervalSinceNow), 60)
        let second = try await client.list(etag: try XCTUnwrap(first.etag))
        XCTAssertNil(second.books, "an unchanged list is a 304")
        XCTAssertEqual(second.etag, first.etag)
        XCTAssertNotNil(second.now, "the 304 tells the server's time")
    }

    func testAWrongTokenIsRefused() async throws {
        let client = try client(token: "rdv_wrong")
        let error = await failure { _ = try await client.list() }
        XCTAssertEqual(error, .token)
    }

    func testAWrongCodeIsRefused() async throws {
        let base = try client().base
        let error = await failure { _ = try await ReadovaClient.pair(code: "ZZZZZZZ9", device: "iPhone", base: base) }
        XCTAssertEqual(error, .code)
    }

    func testWritingIsRefusedForAWrongClockAndAnUnknownBook() async throws {
        let client = try client()
        let future = Int(Date().timeIntervalSince1970) + 86_400
        let clock = await failure { _ = try await client.write(PositionWrite(ts: future, fraction: 0.5), bookID: 1) }
        XCTAssertEqual(clock, .clock)
        let gone = await failure {
            _ = try await client.write(PositionWrite(ts: future - 86_400, fraction: 0.5), bookID: 999_999)
        }
        XCTAssertEqual(gone, .bookGone)
    }
}
