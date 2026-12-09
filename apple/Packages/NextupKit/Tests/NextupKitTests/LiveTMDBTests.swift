import XCTest
@testable import NextupKit

/// Checks against real TMDB data. Runs only where TMDB_READ_ACCESS_TOKEN is set (CI has it) and
/// prints what it found, so the log shows the real Known For rows.
final class LiveTMDBTests: XCTestCase {
    private var client: TMDBClient? {
        guard let token = ProcessInfo.processInfo.environment["TMDB_READ_ACCESS_TOKEN"], !token.isEmpty else { return nil }
        return TMDBClient(language: "en-US", token: { token })
    }

    private func person(_ name: String, in tmdb: TMDBClient) async throws -> PersonDetail {
        let found = try await tmdb.searchAll(name)
        let ref = try XCTUnwrap(found.people.first { $0.name == name })
        let detail = try await tmdb.person(id: ref.id)
        print("LIVE-KNOWN-FOR \(name): " + detail.knownForCredits.map { "\($0.item.title) [\($0.role)]" }.joined(separator: " | "))
        print("LIVE-CREDITS \(name): " + detail.credits.prefix(8).map(\.item.title).joined(separator: " | "))
        return detail
    }

    func testNathanFielderKnownFor() async throws {
        guard let tmdb = client else { throw XCTSkip("No TMDB token") }
        let detail = try await person("Nathan Fielder", in: tmdb)
        let titles = detail.knownForCredits.map(\.item.title)
        XCTAssertTrue(titles.prefix(3).contains("Nathan for You"), "\(titles)")
        XCTAssertTrue(titles.prefix(4).contains("The Rehearsal"), "\(titles)")
        XCTAssertFalse(titles.contains("Rick and Morty"), "\(titles)")
        XCTAssertFalse(titles.contains("The Simpsons"), "\(titles)")
    }

    func testOtherPeopleKnownFor() async throws {
        guard let tmdb = client else { throw XCTSkip("No TMDB token") }
        let nolan = try await person("Christopher Nolan", in: tmdb).knownForCredits.map(\.item.title)
        XCTAssertFalse(nolan.contains { $0.contains("Tonight Show") || $0.contains("Late Show") }, "\(nolan)")
        for name in ["Bryan Cranston", "Stephen Colbert", "Zendaya"] { _ = try await person(name, in: tmdb) }
    }
}
