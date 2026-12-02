import XCTest
@testable import NextupKit

final class WatchTests: XCTestCase {
    func testM3U() {
        let text = """
        #EXTM3U
        #EXTINF:-1 tvg-id="bbc1.uk" tvg-logo="https://x/logo.png" group-title="UK, News",BBC One HD
        #EXTVLCOPT:http-user-agent=VLC
        http://example.com/live/1.ts
        #EXTINF:-1,Plain Channel
        #EXTGRP:Music
        https://example.com/2.m3u8
        #EXTINF:-1,Broken
        not a url
        """
        let channels = M3UParser.parse(text)
        XCTAssertEqual(channels.count, 2)
        XCTAssertEqual(channels[0].name, "BBC One HD")
        XCTAssertEqual(channels[0].group, "UK, News")
        XCTAssertEqual(channels[0].tvgID, "bbc1.uk")
        XCTAssertEqual(channels[0].logo?.absoluteString, "https://x/logo.png")
        XCTAssertEqual(channels[1].group, "Music")
    }

    func testXtreamURL() {
        let url = IPTVPlaylist.xtreamURL(server: "tv.example.com:8080/", username: "me", password: "p&ss")
        XCTAssertEqual(url, "http://tv.example.com:8080/get.php?username=me&password=p%26ss&type=m3u_plus&output=ts")
    }

    func testScheduleIsStableWithinASlot() {
        let start = Date(timeIntervalSince1970: 90 * 60 * 1000)
        let a = ChannelSchedule.index(channelID: "c", count: 50, date: start)
        let b = ChannelSchedule.index(channelID: "c", count: 50, date: start.addingTimeInterval(60 * 89))
        XCTAssertEqual(a, b)
        XCTAssertEqual(ChannelSchedule.slotEnd(date: start.addingTimeInterval(10)), start.addingTimeInterval(90 * 60))
        XCTAssertLessThan(a, 50)
    }

    func testKeywords() {
        XCTAssertEqual(KeywordChannel.keywords(from: "nature documentary, space;  ocean\n"), ["nature documentary", "space", "ocean"])
    }
}
