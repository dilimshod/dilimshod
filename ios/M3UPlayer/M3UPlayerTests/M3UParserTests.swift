import XCTest
@testable import M3UPlayer

final class M3UParserTests: XCTestCase {
    func testAttributesAndCommaInsideQuotes() {
        let channels = M3UParser.parse("""
        #EXTM3U url-tvg="http://epg.example/x.xml"
        #EXTINF:-1 tvg-id="a" tvg-logo="http://l.example/a.png" group-title="Кино, сериалы",Канал 1, HD
        http://s.example/1.m3u8
        """)
        XCTAssertEqual(channels.count, 1)
        XCTAssertEqual(channels[0].name, "Канал 1, HD")
        XCTAssertEqual(channels[0].group, "Кино, сериалы")
        XCTAssertEqual(channels[0].logo?.absoluteString, "http://l.example/a.png")
        XCTAssertEqual(channels[0].url.absoluteString, "http://s.example/1.m3u8")
    }

    func testBOMAndWindowsLineEndings() {
        let channels = M3UParser.parse("\u{FEFF}#EXTM3U\r\n#EXTINF:-1,A\r\nhttp://s.example/a\r\n\r\n#EXTINF:0,B\r\nhttp://s.example/b\r\n")
        XCTAssertEqual(channels.map(\.name), ["A", "B"])
        XCTAssertEqual(channels.map(\.id), [0, 1])
        XCTAssertEqual(channels[1].url.absoluteString, "http://s.example/b")
    }

    func testExtGrpDoesNotLeakToNextChannel() {
        let channels = M3UParser.parse("""
        #EXTINF:-1,A
        #EXTGRP:Новости
        http://s.example/a
        #EXTINF:-1,B
        http://s.example/b
        """)
        XCTAssertEqual(channels.map(\.group), ["Новости", nil])
        XCTAssertEqual(ChannelGroup.make(from: channels).map(\.name), ["Новости", ChannelGroup.ungrouped])
    }

    func testUserAgentVariants() {
        let channels = M3UParser.parse("""
        #EXTINF:-1,A
        #EXTVLCOPT:http-user-agent=VLC/3.0
        http://s.example/a
        #EXTINF:-1,B
        http://s.example/b|User-Agent=My%20Agent&Referer=http://r.example
        #EXTINF:-1,C
        http://s.example/c
        """)
        XCTAssertEqual(channels.map(\.userAgent), ["VLC/3.0", "My Agent", nil])
        XCTAssertEqual(channels[1].url.absoluteString, "http://s.example/b")
    }

    func testBrokenQuoteFallsBackToLastComma() {
        let channels = M3UParser.parse("#EXTINF:-1 group-title=\"Кино,Канал\nhttp://s.example/a")
        XCTAssertEqual(channels.first?.name, "Канал")
    }

    func testPlainListRelativeAndInvalidLines() {
        let base = URL(string: "https://s.example/lists/main.m3u")
        let channels = M3UParser.parse("http://a.example/x.mp3\nsub/y.mp4", baseURL: base)
        XCTAssertEqual(channels.map(\.url.absoluteString),
                       ["http://a.example/x.mp3", "https://s.example/lists/sub/y.mp4"])
        XCTAssertEqual(channels.map(\.name), ["x.mp3", "y.mp4"])
        XCTAssertTrue(M3UParser.parse("<html>\n<body>hello</body>").isEmpty)
    }

    func testDecodesWindows1251() throws {
        let data = try XCTUnwrap("#EXTINF:-1,Первый".data(using: .windowsCP1251))
        XCTAssertEqual(M3UParser.decode(data), "#EXTINF:-1,Первый")
    }

    func testDetectsHLSManifest() {
        XCTAssertTrue(M3UParser.isHLSManifest("#EXTM3U\n#EXT-X-TARGETDURATION:6\n"))
        XCTAssertFalse(M3UParser.isHLSManifest("#EXTM3U\n#EXTINF:-1,A\nhttp://s.example/a"))
    }

    func testLargePlaylist() {
        let entry = "#EXTINF:-1 tvg-logo=\"http://l.example/a.png\" group-title=\"G\",Канал\nhttp://s.example/a\n"
        XCTAssertEqual(M3UParser.parse(String(repeating: entry, count: 20_000)).count, 20_000)
    }
}

final class StreamCandidatesTests: XCTestCase {
    private func urls(_ text: String) -> [String] {
        StreamCandidates.urls(for: URL(string: text)!).map(\.absoluteString)
    }

    func testTransportStreamPrefersHLS() {
        XCTAssertEqual(urls("http://h.example:8080/live/u/p/12.ts?t=1"),
                       ["http://h.example:8080/live/u/p/12.m3u8?t=1", "http://h.example:8080/live/u/p/12.ts?t=1"])
    }

    func testXtreamAddressWithoutExtension() {
        XCTAssertEqual(urls("http://h.example/u/p/12"),
                       ["http://h.example/u/p/12", "http://h.example/live/u/p/12.m3u8"])
        XCTAssertEqual(urls("http://h.example/live/u/p/12").last, "http://h.example/live/u/p/12.m3u8")
    }

    func testOrdinaryAddressIsUnchanged() {
        XCTAssertEqual(urls("https://h.example/a/b/c.m3u8"), ["https://h.example/a/b/c.m3u8"])
    }
}
