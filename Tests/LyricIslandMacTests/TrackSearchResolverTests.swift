import Foundation
import Testing
@testable import LyricIslandMac

// MARK: - Fixtures

private let yoruITunes = """
{
  "resultCount": 4,
  "results": [
    {"trackName": "夜に駆ける", "artistName": "YOASOBI", "collectionName": "THE BOOK", "trackTimeMillis": 258840},
    {"trackName": "夜に駆ける (Piano Ver.)", "artistName": "Piano Echoes", "collectionName": "Tribute to YOASOBI", "trackTimeMillis": 261000},
    {"trackName": "群青", "artistName": "YOASOBI", "collectionName": "群青", "trackTimeMillis": 248444},
    {"trackName": "Racing into the Night", "artistName": "Rap AR Anime", "collectionName": "Anime Hits", "trackTimeMillis": 262000}
  ]
}
"""

private let idolITunes = """
{
  "resultCount": 3,
  "results": [
    {"trackName": "アイドル", "artistName": "YOASOBI", "collectionName": "アイドル", "trackTimeMillis": 213234},
    {"trackName": "Idol", "artistName": "YOASOBI", "collectionName": "Idol", "trackTimeMillis": 213234},
    {"trackName": "アイドル", "artistName": "YOASOBI", "collectionName": "アイドル", "trackTimeMillis": 211733}
  ]
}
"""

private let arrowITunes = """
{
  "resultCount": 5,
  "results": [
    {"trackName": "arrow", "artistName": "トゲナシトゲアリ", "collectionName": "arrow", "trackTimeMillis": 188700},
    {"trackName": "arrow (Instrumental)", "artistName": "トゲナシトゲアリ", "collectionName": "arrow", "trackTimeMillis": 188700},
    {"trackName": "雑踏、僕らの街", "artistName": "トゲナシトゲアリ", "collectionName": "雑踏、僕らの街", "trackTimeMillis": 184200},
    {"trackName": "視界の隅 朽ちる音 (新川崎(仮))", "artistName": "トゲナシトゲアリ", "collectionName": "視界の隅 朽ちる音", "trackTimeMillis": 188500},
    {"trackName": "空白とカタルシス", "artistName": "トゲナシトゲアリ", "collectionName": "空白とカタルシス", "trackTimeMillis": 190300}
  ]
}
"""

private let latinOnlyITunes = """
{
  "resultCount": 1,
  "results": [
    {"trackName": "Blinding Lights", "artistName": "ザ・ウィークエンド", "collectionName": "After Hours", "trackTimeMillis": 200040}
  ]
}
"""

private let yoruDeezerSearch = """
{"data": [
  {"title": "夜に駆ける", "duration": 261, "artist": {"name": "YOASOBI"}, "album": {"title": "夜に駆ける"}},
  {"title": "夜に駆ける (Piano Ver.)", "duration": 261, "artist": {"name": "Piano Echoes"}, "album": {"title": "Tribute"}}
]}
"""

private let idolDeezerSearch = """
{"data": [
  {"title": "咲き誇れ", "duration": 246, "artist": {"name": "YOASOBI"}},
  {"title": "ラブレター", "duration": 212, "artist": {"name": "YOASOBI"}},
  {"title": "モノトーン", "duration": 210, "artist": {"name": "YOASOBI"}}
]}
"""

private let idolDeezerArtists = """
{"data": [{"id": 108153772, "name": "YOASOBI"}, {"id": 330331, "name": "YOSHI"}]}
"""

private let idolDeezerTop = """
{"data": [
  {"title": "アイドル", "duration": 213, "artist": {"name": "YOASOBI"}},
  {"title": "ラブレター", "duration": 212, "artist": {"name": "YOASOBI"}},
  {"title": "夜に駆ける", "duration": 261, "artist": {"name": "YOASOBI"}}
]}
"""

private func makeTrack(
    title: String,
    artists: String = "YOASOBI",
    album: String = "THE BOOK",
    durationMs: Int = 261_013
) -> TrackInfo {
    TrackInfo(id: "spotify:track:test", title: title, artists: artists, album: album, durationMs: durationMs)
}

private func iTunesCandidates(_ json: String) -> [NativeTitleCandidate] {
    TrackSearchResolver.parseITunesCandidates(from: Data(json.utf8))
}

private func deezerCandidates(_ json: String) -> [NativeTitleCandidate] {
    TrackSearchResolver.parseDeezerCandidates(from: Data(json.utf8))
}

// MARK: - Script detection

@Test func latinOnlyTitleNeedsNativeResolution() {
    #expect(TrackSearchResolver.needsNativeTitle("Yoru ni Kakeru"))
    #expect(TrackSearchResolver.needsNativeTitle("Shinunoga E-Wa"))
}

@Test func titlesAlreadyInNativeScriptAreLeftAlone() {
    #expect(!TrackSearchResolver.needsNativeTitle("夜に駆ける"))
    #expect(!TrackSearchResolver.needsNativeTitle("アイドル"))
    #expect(!TrackSearchResolver.needsNativeTitle("晴天"))
}

@Test func emptyOrSymbolOnlyTitleIsIgnored() {
    #expect(!TrackSearchResolver.needsNativeTitle(""))
    #expect(!TrackSearchResolver.needsNativeTitle("   "))
    #expect(!TrackSearchResolver.needsNativeTitle("123"))
}

// MARK: - Candidate selection

@Test func nativeTitleWinsOverPianoCoverAndUnrelatedSong() throws {
    let candidate = try #require(
        TrackSearchResolver.bestCandidate(
            for: makeTrack(title: "Yoru ni Kakeru"),
            candidates: iTunesCandidates(yoruITunes)
        )
    )

    #expect(candidate.title == "夜に駆ける")
    #expect(candidate.artist == "YOASOBI")
}

@Test func romanizedStorefrontDuplicateIsNotUsedAsNativeTitle() {
    // "Idol" exists in the JP store too, but only アイドル represents the native
    // script the Chinese catalogs index.
    let candidate = TrackSearchResolver.bestCandidate(
        for: makeTrack(title: "Idol", album: "アイドル", durationMs: 213_000),
        candidates: iTunesCandidates(idolITunes)
    )

    #expect(candidate?.title == "アイドル")
    #expect(candidate?.durationMs == 213_234)
}

@Test func candidatesWithADifferentLengthAreRejected() {
    let candidate = TrackSearchResolver.bestCandidate(
        for: makeTrack(title: "Shinunoga E-Wa", artists: "Fujii Kaze", album: "HELP EVER HURT NEVER", durationMs: 185_000),
        candidates: iTunesCandidates("""
        {
          "results": [
            {"trackName": "死ぬのがいいわ (Fujii Kaze Stadium Live)", "artistName": "藤井 風", "trackTimeMillis": 200000},
            {"trackName": "死ぬのがいいわ", "artistName": "藤井 風", "trackTimeMillis": 185600}
          ]
        }
        """)
    )

    #expect(candidate?.title == "死ぬのがいいわ")
}

@Test func latinOnlyStorefrontAnswerProducesNoNativeTitle() {
    let candidate = TrackSearchResolver.bestCandidate(
        for: makeTrack(title: "Blinding Lights", artists: "The Weeknd", durationMs: 200_040),
        candidates: iTunesCandidates(latinOnlyITunes)
    )

    #expect(candidate == nil)
}

@Test func bracketedSoundtrackSuffixDoesNotMakeATitleNative() {
    // Apple stacks a Japanese qualifier onto a Latin title; that must not turn
    // an instrumental version into the "native title" of Lemon.
    let candidate = TrackSearchResolver.bestCandidate(
        for: makeTrack(title: "Lemon", artists: "Kenshi Yonezu", album: "STRAY SHEEP", durationMs: 256_000),
        candidates: iTunesCandidates("""
        {
          "results": [
            {"trackName": "Lemon(「アンナチュラル」より) [inst version]", "artistName": "米津玄師", "trackTimeMillis": 256000},
            {"trackName": "Lemon", "artistName": "米津玄師", "trackTimeMillis": 256000}
          ]
        }
        """)
    )

    #expect(candidate == nil)
}

@Test func onlyTheTopStorefrontHitConfirmsTheExistingTitle() {
    let track = makeTrack(title: "arrow", artists: "TOGENASHI TOGEARI", album: "arrow", durationMs: 188_738)
    let candidates = iTunesCandidates("""
    {
      "results": [
        {"trackName": "別の曲", "artistName": "トゲナシトゲアリ", "trackTimeMillis": 188700},
        {"trackName": "arrow", "artistName": "トゲナシトゲアリ", "trackTimeMillis": 188700}
      ]
    }
    """)

    #expect(!TrackSearchResolver.confirmsExistingTitle(for: track, candidates: candidates))
}

@Test func deezerCandidateWithATightDurationWindowIsAccepted() {
    let candidate = TrackSearchResolver.bestCandidate(
        for: makeTrack(title: "Yoru ni Kakeru", durationMs: 261_013),
        candidates: deezerCandidates(yoruDeezerSearch),
        maximumDurationDifferenceMs: 700
    )

    #expect(candidate?.title == "夜に駆ける")
}

@Test func deezerSearchDoesNotAcceptAnotherSongByTheSameArtist() {
    // Deezer ranks by popularity: searching "Idol YOASOBI" returns other YOASOBI
    // songs, and a loose duration window would pick ラブレター (212s, 1s off).
    let candidate = TrackSearchResolver.bestCandidate(
        for: makeTrack(title: "Idol", durationMs: 213_000),
        candidates: deezerCandidates(idolDeezerSearch),
        maximumDurationDifferenceMs: 700
    )

    #expect(candidate == nil)
}

@Test func storefrontListingTheSameLatinTitleMeansNoVariantIsNeeded() {
    // "arrow" is the official title; a same-artist song at 188.5s must not be
    // mistaken for a native title just because it is written in Japanese.
    let track = makeTrack(title: "arrow", artists: "TOGENASHI TOGEARI", album: "arrow", durationMs: 188_738)
    let candidates = iTunesCandidates(arrowITunes)

    #expect(TrackSearchResolver.confirmsExistingTitle(for: track, candidates: candidates))
    #expect(!TrackSearchResolver.confirmsExistingTitle(for: makeTrack(title: "Yoru ni Kakeru"), candidates: iTunesCandidates(yoruITunes)))
}

@Test func coreTitleDropsBracketedQualifiers() {
    #expect(TrackSearchResolver.coreTitle("夜に駆ける (Piano Ver.)") == "夜に駆ける")
    #expect(TrackSearchResolver.coreTitle("死ぬのがいいわ（Live）") == "死ぬのがいいわ")
    #expect(TrackSearchResolver.coreTitle("Lemon") == "Lemon")
}

@Test func missingFieldsAreTolerated() {
    let parsed = iTunesCandidates("""
    {"results": [{"artistName": "YOASOBI"}, {"trackName": "夜に駆ける", "artistName": "YOASOBI"}]}
    """)

    #expect(parsed.count == 1)
    // Without a length there is no way to tell the right recording from a cover.
    #expect(TrackSearchResolver.bestCandidate(for: makeTrack(title: "Yoru ni Kakeru"), candidates: parsed) == nil)
}

// MARK: - Parsing

@Test func deezerSecondsAreConvertedToMilliseconds() {
    let parsed = deezerCandidates(yoruDeezerSearch)

    #expect(parsed.count == 2)
    #expect(parsed[0].title == "夜に駆ける")
    #expect(parsed[0].artist == "YOASOBI")
    #expect(parsed[0].durationMs == 261_000)
}

@Test func deezerArtistSearchParsesIds() throws {
    let artists = TrackSearchResolver.parseDeezerArtists(from: Data(idolDeezerArtists.utf8))

    #expect(artists.count == 2)
    #expect(artists.first?.id == 108_153_772)
    #expect(artists.first?.name == "YOASOBI")
}

@Test func malformedProviderPayloadsYieldNoCandidates() {
    #expect(iTunesCandidates("<html>not json</html>").isEmpty)
    #expect(deezerCandidates("{\"error\":{\"type\":\"Exception\",\"message\":\"Quota limit exceeded\"}}").isEmpty)
    #expect(TrackSearchResolver.parseDeezerArtists(from: Data("{}".utf8)).isEmpty)
}

// MARK: - Name comparison

@Test func artistSimilarityIgnoresCaseAndPunctuation() {
    #expect(TrackSearchResolver.artistSimilarity("Kenshi Yonezu", "kenshi yonezu") == 1)
    #expect(TrackSearchResolver.artistSimilarity("YOASOBI", "YOASOBI, Ayase") > 0.5)
    #expect(TrackSearchResolver.artistSimilarity("Piano Echoes", "YOASOBI") < 0.5)
    #expect(TrackSearchResolver.artistSimilarity("優里", "Yuuri") < 0.5)
}

@Test func diceCoefficientScoresIdenticalAndUnrelatedStrings() {
    #expect(TrackSearchResolver.diceCoefficient("yoasobi", "yoasobi") == 1)
    #expect(TrackSearchResolver.diceCoefficient("yoasobi", "pianoechoes") == 0)
}

// MARK: - Resolver

/// The stub below is process-wide, so these tests must not overlap.
@Suite(.serialized)
struct TrackSearchResolverNetworkTests {
    @Test func putsTheNativeTitleFirstAndReusesTheCache() async {
        let log = RequestLog()
        let session = makeStubbedSession(log: log) { url in
            if url.host == "itunes.apple.com" {
                return (200, Data(yoruITunes.utf8))
            }
            return (404, Data())
        }
        let resolver = TrackSearchResolver(session: session)
        let track = makeTrack(title: "Yoru ni Kakeru")

        let variants = await resolver.variants(for: track)
        let cachedVariants = await resolver.variants(for: track)

        #expect(variants.map(\.title) == ["夜に駆ける", "Yoru ni Kakeru"])
        #expect(variants.first?.artists == "YOASOBI")
        #expect(cachedVariants == variants)
        #expect(log.count == 1)
    }

    @Test func fallsBackToDeezerSearchWhenAppleHasNoNativeTitle() async {
        let session = makeStubbedSession { url in
            if url.host == "itunes.apple.com" {
                return (200, Data(latinOnlyITunes.utf8))
            }
            if url.absoluteString.contains("api.deezer.com/search?") {
                return (200, Data(yoruDeezerSearch.utf8))
            }
            return (404, Data())
        }
        let resolver = TrackSearchResolver(session: session)

        let variants = await resolver.variants(for: makeTrack(title: "Yoru ni Kakeru"))

        #expect(variants.map(\.title) == ["夜に駆ける", "Yoru ni Kakeru"])
    }

    @Test func usesDeezerArtistTopTracksWhenSearchMissesTheTitle() async {
        let session = makeStubbedSession { url in
            if url.host == "itunes.apple.com" {
                return (200, Data(latinOnlyITunes.utf8))
            }
            if url.absoluteString.contains("/search/artist") {
                return (200, Data(idolDeezerArtists.utf8))
            }
            if url.absoluteString.contains("/top?limit=") {
                return (200, Data(idolDeezerTop.utf8))
            }
            if url.absoluteString.contains("api.deezer.com/search?") {
                return (200, Data(idolDeezerSearch.utf8))
            }
            return (404, Data())
        }
        let resolver = TrackSearchResolver(session: session)

        let variants = await resolver.variants(for: makeTrack(title: "Idol", album: "アイドル", durationMs: 213_000))

        #expect(variants.map(\.title) == ["アイドル", "Idol"])
        #expect(variants.first?.artists == "YOASOBI")
    }

    @Test func keepsTheSpotifyTitleWhenTheStoreAlreadyListsIt() async {
        let log = RequestLog()
        let session = makeStubbedSession(log: log) { url in
            if url.host == "itunes.apple.com" {
                return (200, Data(arrowITunes.utf8))
            }
            return (404, Data())
        }
        let resolver = TrackSearchResolver(session: session)
        let track = makeTrack(title: "arrow", artists: "TOGENASHI TOGEARI", album: "arrow", durationMs: 188_738)

        let variants = await resolver.variants(for: track)

        #expect(variants == [TrackSearchVariant(title: "arrow", artists: "TOGENASHI TOGEARI")])
        // The answer is conclusive, so Deezer is never asked.
        #expect(log.count == 1)
    }

    @Test func prefersTheNativeTitleEvenWhenTheStoreAlsoListsTheLatinOne() async {
        let session = makeStubbedSession { url in
            if url.host == "itunes.apple.com" {
                return (200, Data(idolITunes.utf8))
            }
            return (404, Data())
        }
        let resolver = TrackSearchResolver(session: session)

        let variants = await resolver.variants(for: makeTrack(title: "Idol", album: "アイドル", durationMs: 213_000))

        #expect(variants.map(\.title) == ["アイドル", "Idol"])
    }

    @Test func skipsTheNetworkForNativeTitles() async {
        let log = RequestLog()
        let session = makeStubbedSession(log: log) { _ in (200, Data("{}".utf8)) }
        let resolver = TrackSearchResolver(session: session)

        let variants = await resolver.variants(for: makeTrack(title: "夜に駆ける"))

        #expect(variants == [TrackSearchVariant(title: "夜に駆ける", artists: "YOASOBI")])
        #expect(log.count == 0)
    }

    @Test func survivesFailedStoreRequests() async {
        let session = makeStubbedSession { _ in (503, Data()) }
        let resolver = TrackSearchResolver(session: session)

        let variants = await resolver.variants(for: makeTrack(title: "Yoru ni Kakeru"))

        #expect(variants == [TrackSearchVariant(title: "Yoru ni Kakeru", artists: "YOASOBI")])
    }
}

// MARK: - Helpers

private final class RequestLog: @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [URL] = []

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return urls.count
    }

    func record(_ url: URL) {
        lock.lock()
        urls.append(url)
        lock.unlock()
    }
}

private final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var responder: ((URL) -> (Int, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let responder = Self.responder, let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }

        let (status, data) = responder(url)
        guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private func makeStubbedSession(
    log: RequestLog? = nil,
    responder: @escaping (URL) -> (Int, Data)
) -> URLSession {
    StubURLProtocol.responder = { url in
        log?.record(url)
        return responder(url)
    }
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [StubURLProtocol.self]
    return URLSession(configuration: configuration)
}
