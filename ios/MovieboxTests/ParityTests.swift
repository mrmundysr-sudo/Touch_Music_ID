import XCTest
@testable import Moviebox

final class ParityTests: XCTestCase {
    func testCatalogAcceptsBothOriginalHomeAndTypedSearch() throws {
        let home = #"{"id":"123","provider":"moviebox","title":"Test","stype":2,"release_year":"2025","cover_url":"https://example/a.png"}"#
        let search = #"{"id":{"provider":"moviebox","value":"123"},"title":"Test","media_type":"series","year":"2025","poster_url":"https://example/a.png"}"#
        let a = try JSONDecoder().decode(CatalogItem.self, from: Data(home.utf8))
        let b = try JSONDecoder().decode(CatalogItem.self, from: Data(search.utf8))
        XCTAssertEqual(a, b)
        XCTAssertEqual(try JSONDecoder().decode(CatalogItem.self, from: JSONEncoder().encode(a)), a)
    }
    func testPlaylistKeepsHeadersGuidesAndResetsBetweenChannels() throws {
        let text = """
        #EXTM3U x-tvg-url="https://example/guide.xml.gz"
        #EXTINF:-1 tvg-id="A" group-title="News",First
        #EXTVLCOPT:http-user-agent=UA/1
        https://example/live.m3u8|Referer=https%3A%2F%2Fexample%2Fwatch
        #EXTINF:-1 tvg-id="B",Second
        https://example/second.mp4
        """
        let result = try M3U.parse(text, sourceID: "one")
        XCTAssertEqual(result.guides, ["https://example/guide.xml.gz"])
        XCTAssertEqual(result.streams.count, 2)
        XCTAssertEqual(result.streams[0].headers.count, 2)
        XCTAssertEqual(result.streams[0].group, "News")
        XCTAssertTrue(result.streams[1].headers.isEmpty)
        XCTAssertTrue(result.streams[1].group.isEmpty)
    }
    func testGuideRecoversProgrammeBeforeChannelAndFiltersUnrelatedShows() throws {
        let start = try XCTUnwrap(XMLTV.date("20261202120000 +0000"))
        let stream = TVStream(sourceID: "one", name: "Local News", url: "https://example/live.m3u8")
        let text = """
        <tv><programme channel="news" start="20261202120000 +0000" stop="20261202130000 +0000"><title>Lunch News</title><desc>Headlines</desc></programme><channel id="news"><display-name>Local News</display-name></channel><channel id="other"><display-name>Other</display-name></channel><programme channel="other" start="20261202120000 +0000" stop="20261202130000 +0000"><title>Unrelated</title></programme></tv>
        """
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data(text.utf8).write(to: url); defer { try? FileManager.default.removeItem(at: url) }
        let feed = try XMLTV.decode(file: url, stations: [Station(id: stream.stationKey, streams: [stream])], mappings: [:], now: start)
        XCTAssertEqual(feed.channels.count, 2); XCTAssertEqual(feed.programs.map(\.title), ["Lunch News"])
    }
    func testDisabledSourceDoesNotRemoveSavedAlternativeOrFavorites() {
        var state = TVState(); state.sources = [TVSource(id: "a", name: "A", location: "a"), TVSource(id: "b", name: "B", location: "b", enabled: false)]
        state.streams = [TVStream(sourceID: "a", epgID: "same", name: "News", url: "https://example/1"), TVStream(sourceID: "b", epgID: "same", name: "News", url: "https://example/2")]
        XCTAssertEqual(TVLogic.stations(state).count, 1); XCTAssertEqual(TVLogic.stations(state)[0].streams.count, 1)
        state.sources[1].enabled = true; XCTAssertEqual(TVLogic.stations(state)[0].streams.count, 2)
    }
    func testRokuQueryAndSourcePolicyDoNotLoseSignedParameters() throws {
        let source = PlaybackSource(url: "https://example/video.m3u8?a=1&b=2", headers: [["Referer", "https://example/watch"], ["User-Agent", "UA/1"]])
        let values = try RokuSourcePolicy.headers(source)
        let query = ReceiverPlayer.query(url: source.url, format: "hls", referer: values.0, userAgent: values.1)
        XCTAssertTrue(query.contains("%3Fa%3D1%26b%3D2")); XCTAssertTrue(query.contains("useragent=UA%2F1"))
        XCTAssertThrowsError(try RokuSourcePolicy.headers(PlaybackSource(url: source.url, headers: [["Cookie", "private"]])))
        XCTAssertTrue(RokuSourcePolicy.address("192.168.1.50")); XCTAssertFalse(RokuSourcePolicy.address("192.168.1.999")); XCTAssertFalse(RokuSourcePolicy.address("192.168.1.2/launch/dev"))
    }
    func testHLSHeaderBridgeRewritesKeysAndSegments() {
        let proxy = HeaderProxy()
        let result = proxy.rewriteHLS("#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI=\"key.bin\"\n#EXTINF:8,\nsegment.ts?token=abc\n", base: URL(string: "https://example/live/master.m3u8")!)
        XCTAssertFalse(result.contains("key.bin")); XCTAssertFalse(result.contains("token=abc")); XCTAssertTrue(result.contains("http://127.0.0.1:"))
    }
    func testFilterPreservesUnlabelledTitle() { XCTAssertTrue(CatalogFilter.hides("Movie [Hindi]")); XCTAssertTrue(CatalogFilter.hides("Movie Hindi-Dubbed")); XCTAssertFalse(CatalogFilter.hides("Hindi Medium")) }
    func testDASHBridgeKeepsTemplatesAndInheritedBaseURLs() throws {
        let proxy = HeaderProxy()
        let xml = #"<MPD xmlns="urn:mpeg:dash:schema:mpd:2011"><BaseURL>https://cdn.example/a/</BaseURL><Period><AdaptationSet><SegmentTemplate media="$RepresentationID$/seg-$Number%05d$.m4s?token=abc&amp;x=1" initialization="$RepresentationID$/init.mp4"/><Representation id="v1" bandwidth="100"/></AdaptationSet></Period></MPD>"#
        let out = try DASHBridge.rewrite(xml, base: URL(string: "https://example/master.mpd")!) { proxy.manifestURL($0, base: $1) }
        XCTAssertFalse(out.contains("https://cdn.example")); XCTAssertTrue(out.contains("$Number%05d$")); XCTAssertTrue(out.contains("$RepresentationID$")); XCTAssertTrue(out.contains("token=abc&amp;x=1"))
        XCTAssertTrue(out.contains("http://127.0.0.1:")); XCTAssertTrue(out.contains("xmlns=\"urn:mpeg:dash:schema:mpd:2011\""))
        let template = try XCTUnwrap(proxy.manifestURL("$RepresentationID$/seg-$Number%05d$.m4s?token=abc&x=1", base: URL(string: "https://cdn.example/a/")!))
        let expanded = template.replacingOccurrences(of: "$RepresentationID$", with: "v1").replacingOccurrences(of: "$Number%05d$", with: "00002")
        let url = try XCTUnwrap(URLComponents(string: expanded))
        XCTAssertEqual(proxy.lookup(url.percentEncodedPath + (url.percentEncodedQuery.map { "?" + $0 } ?? ""))?.absoluteString, "https://cdn.example/a/v1/seg-00002.m4s?token=abc&x=1")
    }
    func testGuideAliasesAndLocalMarketsMatchWithoutMergingAffiliates() {
        let stream = TVStream(sourceID: "a", epgID: "News.us@HD", name: "News", url: "https://example/1")
        let index = GuideIndex([GuideChannel(id: "News.us@SD", name: "News")])
        XCTAssertEqual(index.match(Station(id: stream.stationKey, streams: [stream]), override: nil), "News.us@SD")
        XCTAssertNotEqual(TVLogic.canonical("ABC.us@WFTV"), TVLogic.canonical("ABC.us@WABC"))
        let local = TVStream(sourceID: "a", name: "ABC Orlando WFTV 9", url: "https://example/2")
        XCTAssertEqual(GuideIndex([GuideChannel(id: "orlando", name: "ABC Orlando")]).match(Station(id: local.stationKey, streams: [local]), override: nil), "orlando")
    }
    func testNativeEngineFFIRejectsInvalidRequests() async throws {
        do { let _: [CatalogItem] = try await Engine.shared.call(["op": "unsupported", "provider": "unknown"]); XCTFail("Expected error") } catch { XCTAssertTrue(error.localizedDescription.contains("Unknown provider")) }
    }
}
