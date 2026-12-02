import XCTest
@testable import NextupKit

/// X-Ray sync on real releases. Each fixture holds Amazon's cue timing for a movie, the cue timing of
/// one OpenSubtitles file for another release of it (no text), and "truth": pairs of the same line in
/// both, matched by their words when the fixture was made. The sync never sees the truth.
final class XRayTests: XCTestCase {
    private struct Fixture: Decodable {
        let imdb: String
        let `case`: String
        let reference: [[Double]]
        let scenes: [Double]
        let file: [[Double]]
        let truth: [[Double]]

        var referenceCues: [XRaySync.Cue] { reference.map { XRaySync.Cue(start: $0[0], end: $0[1]) } }
        var fileCues: [XRaySync.Cue] { file.map { XRaySync.Cue(start: $0[0], end: $0[1]) } }

        func scene(_ ms: Double) -> Int { max(0, XRaySync.lowerBound(scenes, ms + 0.5) - 1) }
    }

    private func fixture(_ name: String) throws -> Fixture {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures/XRay"))
        return try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
    }

    /// Share of truth lines placed in the right scene, and share within a second of the right time.
    private func score(_ timing: XRaySync.Timing, _ f: Fixture, only window: ClosedRange<Double>? = nil) -> (scene: Double, second: Double) {
        let pairs = f.truth.filter { window?.contains($0[1]) ?? true }
        var scene = 0, second = 0
        for pair in pairs {
            let mapped = timing.amazonTime(pair[1] / 1000) * 1000
            if f.scene(mapped) == f.scene(pair[0]) { scene += 1 }
            if abs(mapped - pair[0]) < 1000 { second += 1 }
        }
        return (Double(scene) / Double(max(pairs.count, 1)), Double(second) / Double(max(pairs.count, 1)))
    }

    private func assertSyncs(_ name: String, scene minScene: Double = 0.97, second minSecond: Double = 0.9, reliable: Bool = true,
                             file: StaticString = #filePath, line: UInt = #line) throws {
        let f = try fixture(name)
        let timing = try XCTUnwrap(XRaySync.sync(reference: f.referenceCues, file: f.fileCues), file: file, line: line)
        let result = score(timing, f)
        let naive = score(.identity, f)
        if reliable { XCTAssertTrue(timing.isReliable, "\(name): lift \(timing.lift)", file: file, line: line) }
        XCTAssertGreaterThanOrEqual(result.scene, minScene, "\(name): right scene (no sync: \(naive.scene))", file: file, line: line)
        XCTAssertGreaterThanOrEqual(result.second, minSecond, "\(name): within a second", file: file, line: line)
    }

    func testPALReleaseWithACut() throws { try assertSyncs("pal_with_cut") }
    func testPALTVEditWithManyCuts() throws { try assertSyncs("pal_tv_edit") }
    func testSubtitlesJoinedFromTwoParts() throws { try assertSyncs("joined_two_parts") }
    func testOddFrameRate() throws { try assertSyncs("odd_rate") }
    func testCutWithSeveralOffsets() throws { try assertSyncs("several_cuts") }
    func testNTSC24WithLongIntroOffset() throws { try assertSyncs("ntsc_24_offset") }
    func testSameTimingAsAmazon() throws { try assertSyncs("plain") }
    /// Lines in this file are timed loosely (about 0.7 s late on average), but scenes still land. Over the
    /// whole file the fit is too loose to trust; the player keeps the trusted fit from the early lines
    /// (see `testEarlyLinesAreEnoughForWhatFollows`).
    func testLooselyTimedSubtitles() throws { try assertSyncs("loose_timing", scene: 0.97, second: 0.5, reliable: false) }

    func testPALAndCutAreFound() throws {
        let f = try fixture("pal_with_cut")
        let timing = try XCTUnwrap(XRaySync.sync(reference: f.referenceCues, file: f.fileCues))
        XCTAssertEqual(timing.segments[0].rate, 24000.0 / 1001 / 25, accuracy: 0.0001)
        XCTAssertGreaterThanOrEqual(timing.segments.count, 2)
    }

    /// While watching, only the lines shown so far are known: after the first 40 the next stretch maps right.
    func testEarlyLinesAreEnoughForWhatFollows() throws {
        for name in ["plain", "ntsc_24_offset", "pal_with_cut", "odd_rate", "loose_timing"] {
            let f = try fixture(name)
            let seen = Array(f.fileCues.prefix(40))
            let timing = try XCTUnwrap(XRaySync.sync(reference: f.referenceCues, file: seen), name)
            XCTAssertTrue(timing.isReliable, "\(name): lift \(timing.lift)")
            let last = seen.last!.start
            XCTAssertGreaterThanOrEqual(score(timing, f, only: last...(last + 300_000)).scene, 0.95, name)
        }
    }

    /// Another movie's subtitles must not pass as a match (the first 60 lines, as while watching).
    func testWrongMovieIsRejected() throws {
        let names = ["plain", "ntsc_24_offset", "pal_with_cut", "several_cuts", "odd_rate"]
        for a in names {
            for b in names where a != b {
                let reference = try fixture(a).referenceCues, file = Array(try fixture(b).fileCues.prefix(60))
                let timing = XRaySync.sync(reference: reference, file: file)
                XCTAssertFalse(timing?.isReliable ?? false, "\(b) on \(a): lift \(timing?.lift ?? 0)")
            }
        }
    }

    func testRuntimeEstimateSpotsPALSpeedUp() {
        let runtime = 6000.0
        XCTAssertEqual(XRaySync.estimate(fileDuration: runtime * 24000 / 1001 / 25, amazonRuntime: runtime).segments[0].rate,
                       24000.0 / 1001 / 25, accuracy: 0.0001)
        XCTAssertEqual(XRaySync.estimate(fileDuration: runtime + 40, amazonRuntime: runtime).segments[0].rate, 1)
        XCTAssertEqual(XRaySync.estimate(fileDuration: runtime * 1.2, amazonRuntime: runtime).segments[0].rate, 1)
        XCTAssertEqual(XRaySync.estimate(fileDuration: 0, amazonRuntime: runtime), .identity)
    }

    func testNonSpeechCuesAreIgnored() {
        XCTAssertTrue(XRaySync.isNonSpeech("[door slams]"))
        XCTAssertTrue(XRaySync.isNonSpeech("♪ ♪"))
        XCTAssertTrue(XRaySync.isNonSpeech("(laughing)\n[music]"))
        XCTAssertTrue(XRaySync.isNonSpeech("  "))
        XCTAssertFalse(XRaySync.isNonSpeech("[sighs] I don't have time."))
        XCTAssertFalse(XRaySync.isNonSpeech("- Will?\n- Yes."))
    }

    func testCollectorKeepsNewSpokenLinesInOrder() {
        var collector = XRayCueCollector()
        XCTAssertTrue(collector.observe(start: 20, end: 22, text: "Second."))
        XCTAssertTrue(collector.observe(start: 10, end: 12, text: "First."))
        XCTAssertFalse(collector.observe(start: 10.02, end: 12, text: "First."))
        XCTAssertFalse(collector.observe(start: 30, end: 31, text: "[thunder]"))
        XCTAssertEqual(collector.cues.map(\.start), [10_000, 20_000])
        XCTAssertFalse(collector.shouldRefit)
        for i in 0..<10 { collector.observe(start: 40 + Double(i) * 3, end: 41 + Double(i) * 3, text: "Line \(i)") }
        XCTAssertTrue(collector.shouldRefit)
        collector.markFitted()
        XCTAssertFalse(collector.shouldRefit)
    }

    func testAmazonParserReadsPeopleMusicAndTrivia() throws {
        let json = """
        {"page": {"pageTitle": "Test Movie", "sections": {"center": {"widgets": [
          {"items": [
            {"id": "/name/nm1", "item": {"blueprint": {"id": "XrayPersonItem"}, "textMap": {"PRIMARY": "Actor One", "SECONDARY": "Hero"}}},
            {"id": "/music/m1", "item": {"blueprint": {"id": "XrayMusicItem"}, "textMap": {"PRIMARY": "Song A", "SECONDARY": "The Band"}}},
            {"id": "/fact/f1", "item": {"blueprint": {"id": "XrayFactItem"}, "textMap": {"PRIMARY": "A fun fact."}}}
          ]},
          {"partitionedChangeList": [
            {"timeRange": {"startTime": 0, "endTime": 60000}, "changesCollection": [
              {"itemId": "/name/nm1", "timeRange": {"startTime": 5000}},
              {"itemId": "/music/m1"},
              {"itemId": "/fact/f1"}
            ]}
          ]}
        ]}}}}
        """
        let root = try JSONDecoder().decode([String: JSONValue].self, from: Data(json.utf8))
        let title = try XCTUnwrap(AmazonXRayParser.title(from: root, asin: "B000000001", imdbID: "tt1", fallbackTitle: ""))
        XCTAssertEqual(title.title, "Test Movie")
        XCTAssertEqual(title.people(at: 6).map(\.name), ["Actor One"])
        XCTAssertEqual(title.people(at: 6).first?.character, "Hero")
        XCTAssertEqual(title.songs(at: 10).map(\.title), ["Song A"])
        XCTAssertEqual(title.songs(at: 10).first?.artist, "The Band")
        XCTAssertEqual(title.facts(at: 10).map(\.text), ["A fun fact."])
        XCTAssertTrue(title.hasExtras)
    }

    func testTitleDecodesAndFindsWhoIsOnScreen() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "tt1637688", withExtension: "json", subdirectory: "Fixtures/XRay"))
        let title = try JSONDecoder().decode(XRayTitle.self, from: Data(contentsOf: url))
        XCTAssertEqual(title.title, "In Time")
        XCTAssertEqual(title.imdbID, "tt1637688")
        XCTAssertEqual(title.cast.first?.name, "Justin Timberlake")
        XCTAssertEqual(title.cast.first?.character, "Will Salas")
        XCTAssertGreaterThan(title.cues.count, 1000)
        // Scene 2 runs 52-225 s: Timberlake from 62 s, Olivia Wilde from 127 s.
        XCTAssertEqual(title.people(at: 30).map(\.name), [])
        XCTAssertEqual(title.people(at: 70).map(\.name), ["Justin Timberlake"])
        XCTAssertEqual(title.people(at: 130).map(\.name), ["Justin Timberlake", "Olivia Wilde"])
        XCTAssertEqual(title.sceneCast(at: 70).map(\.name), ["Justin Timberlake", "Olivia Wilde"])
        XCTAssertNil(title.sceneIndex(at: title.runtime + 10))
    }
}
