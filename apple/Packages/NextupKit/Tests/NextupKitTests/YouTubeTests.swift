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

    func testStreamPick() {
        let player = json(#"{"streamingData":{"adaptiveFormats":[{"url":"https://v/1080avc","mimeType":"video/mp4; codecs=\"avc1.640028\"","height":1080,"bitrate":4000},{"url":"https://v/2160av1","mimeType":"video/mp4; codecs=\"av01\"","height":2160},{"url":"https://v/720avc","mimeType":"video/mp4; codecs=\"avc1\"","height":720},{"signatureCipher":"s=x","mimeType":"video/mp4; codecs=\"avc1\"","height":1440},{"url":"https://a/opus","mimeType":"audio/webm; codecs=\"opus\"","bitrate":160000},{"url":"https://a/aac","mimeType":"audio/mp4; codecs=\"mp4a.40.2\"","bitrate":128000}],"formats":[{"url":"https://m/360","mimeType":"video/mp4; codecs=\"avc1, mp4a\"","height":360}]}}"#)
        let picked = YouTubeClient.pick(player, maxHeight: 1080, client: "VISIONOS")
        XCTAssertEqual(picked.video?.url.absoluteString, "https://v/1080avc")
        XCTAssertEqual(picked.audio?.absoluteString, "https://a/aac")
        XCTAssertEqual(picked.single?.url.absoluteString, "https://m/360")
        XCTAssertEqual(picked.single?.hls, false)

        let hls = json(#"{"streamingData":{"hlsManifestUrl":"https://h/index.m3u8","adaptiveFormats":[{"url":"https://v/720","mimeType":"video/mp4; codecs=\"avc1\"","height":720}]}}"#)
        let fromHLS = YouTubeClient.pick(hls, maxHeight: 1080, client: "IOS")
        XCTAssertEqual(fromHLS.single?.hls, true)
        XCTAssertNil(fromHLS.video, "silent video without an audio stream is not offered")
    }

    func testIMDbPick() {
        let answer = json(#"{"data":{"title":{"primaryVideos":{"edges":[{"node":{"playbackURLs":[{"url":"https://i/auto.m3u8","videoMimeType":"M3U8","displayName":{"value":"AUTO"}},{"url":"https://i/1080.mp4","videoMimeType":"MP4","displayName":{"value":"1080p"}},{"url":"https://i/sd.mp4","videoMimeType":"MP4","displayName":{"value":"SD"}}]}}]}}}}"#)
        XCTAssertEqual(IMDbTrailer.pick(answer, maxHeight: 1080)?.url.absoluteString, "https://i/1080.mp4")
        XCTAssertEqual(IMDbTrailer.pick(answer, maxHeight: 720)?.height, 360)
    }
}
