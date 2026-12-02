import XCTest
@testable import NextupKit

final class YouTubeTests: XCTestCase {
    private func json(_ text: String) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? [:]
    }

    func testSearchParsing() {
        let answer = json(#"{"contents":{"sectionListRenderer":{"contents":[{"itemSectionRenderer":{"contents":[{"videoRenderer":{"videoId":"dQw4w9WgXcQ","title":{"runs":[{"text":"Never Gonna"},{"text":" Give You Up"}]},"ownerText":{"runs":[{"text":"Rick Astley"}]},"lengthText":{"simpleText":"3:33"}}},{"adSlotRenderer":{}}]}}]}}}"#)
        let videos = YouTubeClient.videos(in: answer)
        XCTAssertEqual(videos.count, 1)
        XCTAssertEqual(videos[0].title, "Never Gonna Give You Up")
        XCTAssertEqual(videos[0].channel, "Rick Astley")
        XCTAssertEqual(videos[0].duration, "3:33")
    }

    func testBestProgressive() {
        let player = json(#"{"streamingData":{"formats":[{"url":"https://a/360","mimeType":"video/mp4; codecs=\"avc1\"","height":360},{"url":"https://a/720","mimeType":"video/mp4; codecs=\"avc1\"","height":720},{"url":"https://a/webm","mimeType":"video/webm","height":1080}]}}"#)
        XCTAssertEqual(YouTubeClient.bestProgressive(player, maxHeight: 1080)?.height, 720)
        XCTAssertEqual(YouTubeClient.bestProgressive(player, maxHeight: 480)?.height, 360)
    }

    func testIMDbPick() {
        let answer = json(#"{"data":{"title":{"primaryVideos":{"edges":[{"node":{"playbackURLs":[{"url":"https://i/auto.m3u8","videoMimeType":"M3U8","displayName":{"value":"AUTO"}},{"url":"https://i/1080.mp4","videoMimeType":"MP4","displayName":{"value":"1080p"}},{"url":"https://i/sd.mp4","videoMimeType":"MP4","displayName":{"value":"SD"}}]}}]}}}}"#)
        XCTAssertEqual(IMDbTrailer.pick(answer, maxHeight: 1080)?.url.absoluteString, "https://i/1080.mp4")
        XCTAssertEqual(IMDbTrailer.pick(answer, maxHeight: 720)?.height, 360)
    }
}
