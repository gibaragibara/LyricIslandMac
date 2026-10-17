import Foundation

/// One title/artist pair to try against a lyrics catalog, most promising first.
struct TrackSearchVariant: Codable, Equatable, Sendable {
    var title: String
    var artists: String
}

/// A storefront answer that carries a script-native title.
struct NativeTitleCandidate: Equatable, Sendable {
    var title: String
    var artist: String
    var durationMs: Int?
}

/// A Deezer artist entry, kept separate so the lookup stays testable.
struct DeezerArtistRef: Equatable, Sendable {
    var id: Int
    var name: String
}

/// Recovers the script-native title of the playing track before the lyrics
/// helper searches Chinese catalogs.
///
/// Spotify localizes CJK titles per market: an account in India sees
/// "Yoru ni Kakeru", while NetEase and QQ Music index 夜に駆ける. Searching the
/// romanized title matches the wrong song or nothing at all, so the native title
/// is looked up in a metadata storefront first. The romanized title stays as the
/// fallback variant.
///
/// Providers, in order: Apple's Japanese storefront, then Deezer's search, then
/// the top tracks of the Deezer artist (which also catches titles that are
/// translated rather than romanized, e.g. "Idol" → アイドル).
actor TrackSearchResolver {
    private let session: URLSession
    private var cache = LRUCache<String, [TrackSearchVariant]>(maxSize: 50)

    private static let requestTimeout: TimeInterval = 6
    /// Resolution only runs for plausibly real playback lengths; spotifast
    /// reports a full day when Spotify gives it no length.
    private static let maximumTrackDurationMs = 60 * 60 * 1_000
    /// Deezer ranks by popularity rather than by title relevance, so a loose
    /// duration window would happily hand back a different song by the same
    /// artist. Deezer also reports whole seconds, hence the sub-second slack.
    private static let deezerDurationToleranceMs = 700
    /// Storefront search ranks by relevance, so only the first few entries can
    /// be "the" song; deeper entries are other songs by the same artist.
    private static let searchCandidateLimit = 2
    /// The artist's top list is popularity-ranked, not query-ranked.
    private static let artistTopCandidateLimit = 19

    init(session: URLSession = .shared) {
        self.session = session
    }

    /// Variants in priority order: the native title when one was found, then the
    /// title Spotify reported.
    func variants(for track: TrackInfo) async -> [TrackSearchVariant] {
        let original = TrackSearchVariant(
            title: track.title.trimmingCharacters(in: .whitespacesAndNewlines),
            artists: track.artists
        )
        guard Self.needsNativeTitle(track.title) else {
            return [original]
        }

        let key = "\(track.title)|\(track.artists)|\(track.durationMs)"
        if let cached = cache.get(key) {
            return cached
        }

        var resolved: [TrackSearchVariant] = []
        if let native = await nativeVariant(for: track), native != original {
            resolved.append(native)
        }
        resolved.append(original)
        cache.set(resolved, forKey: key)
        return resolved
    }

    /// What a provider told us about the title.
    private enum ProviderOutcome {
        /// A native-script title for the same recording.
        case native(NativeTitleCandidate)
        /// The provider already lists this exact title, so Spotify is not
        /// romanizing anything and no search variant is needed.
        case titleIsAlreadyNative
        /// Nothing conclusive; ask the next provider.
        case inconclusive
    }

    /// Providers run in order and the first confident answer wins, so a resolved
    /// Japanese song costs one request and a western song falls through quietly.
    private func nativeVariant(for track: TrackInfo) async -> TrackSearchVariant? {
        let itunes = await iTunesCandidates(for: track)
        switch Self.outcome(for: track, candidates: itunes, maximumIndex: Self.searchCandidateLimit) {
        case .native(let candidate):
            return variant(for: track, from: candidate)
        case .titleIsAlreadyNative:
            return nil
        case .inconclusive:
            break
        }

        let deezer = await deezerSearchCandidates(for: track)
        switch Self.outcome(
            for: track,
            candidates: deezer,
            maximumIndex: Self.searchCandidateLimit,
            maximumDurationDifferenceMs: Self.deezerDurationToleranceMs
        ) {
        case .native(let candidate):
            return variant(for: track, from: candidate)
        case .titleIsAlreadyNative:
            return nil
        case .inconclusive:
            break
        }

        let topTracks = await deezerArtistTopCandidates(for: track)
        switch Self.outcome(
            for: track,
            candidates: topTracks,
            maximumIndex: Self.artistTopCandidateLimit,
            maximumDurationDifferenceMs: Self.deezerDurationToleranceMs
        ) {
        case .native(let candidate):
            return variant(for: track, from: candidate)
        case .titleIsAlreadyNative, .inconclusive:
            return nil
        }
    }

    private func variant(for track: TrackInfo, from candidate: NativeTitleCandidate) -> TrackSearchVariant {
        // Deezer and Apple both localize foreign artist names ("ザ・ウィークエンド"),
        // so only swap the artist when the answer is itself in a native script.
        TrackSearchVariant(
            title: candidate.title,
            artists: Self.containsCJK(candidate.artist) ? candidate.artist : track.artists
        )
    }

    // MARK: - Providers

    private func iTunesCandidates(for track: TrackInfo) async -> [NativeTitleCandidate] {
        var components = URLComponents(string: "https://itunes.apple.com/search")
        components?.queryItems = [
            URLQueryItem(name: "term", value: String("\(track.title) \(track.artists)".prefix(200))),
            URLQueryItem(name: "country", value: "jp"),
            URLQueryItem(name: "media", value: "music"),
            URLQueryItem(name: "entity", value: "song"),
            URLQueryItem(name: "limit", value: "15"),
        ]
        guard let url = components?.url, let data = await fetch(url) else {
            return []
        }
        return Self.parseITunesCandidates(from: data)
    }

    private func deezerSearchCandidates(for track: TrackInfo) async -> [NativeTitleCandidate] {
        var components = URLComponents(string: "https://api.deezer.com/search")
        components?.queryItems = [
            URLQueryItem(name: "q", value: String("\(track.title) \(track.artists)".prefix(200))),
            URLQueryItem(name: "limit", value: "25"),
        ]
        guard let url = components?.url, let data = await fetch(url) else {
            return []
        }
        return Self.parseDeezerCandidates(from: data)
    }

    /// Deezer ranks by popularity, so a translated title ("Idol") can miss the
    /// song in search results while its artist's top tracks still contain アイドル.
    private func deezerArtistTopCandidates(for track: TrackInfo) async -> [NativeTitleCandidate] {
        let primaryArtist = track.artists
            .split(separator: ",")
            .first
            .map(String.init)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? track.artists
        guard !primaryArtist.isEmpty else {
            return []
        }

        var components = URLComponents(string: "https://api.deezer.com/search/artist")
        components?.queryItems = [
            URLQueryItem(name: "q", value: String(primaryArtist.prefix(120))),
            URLQueryItem(name: "limit", value: "5"),
        ]
        guard let searchURL = components?.url, let searchData = await fetch(searchURL) else {
            return []
        }

        // Ambiguous names ("Eve") match several artists; trusting the first hit is
        // safer than pooling them, which lets an unrelated artist's song match on
        // length alone.
        let artists = Self.parseDeezerArtists(from: searchData)
        guard let artist = artists.first(where: { Self.artistSimilarity(primaryArtist, $0.name) >= 0.8 }),
              let topURL = URL(string: "https://api.deezer.com/artist/\(artist.id)/top?limit=100"),
              let topData = await fetch(topURL)
        else {
            return []
        }
        return Self.parseDeezerCandidates(from: topData)
    }

    private func fetch(_ url: URL) async -> Data? {
        var request = URLRequest(url: url)
        request.timeoutInterval = Self.requestTimeout
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                return nil
            }
            return data
        } catch {
            // Enrichment is best effort: a failure just falls back to the title
            // Spotify reported.
            return nil
        }
    }

    // MARK: - Parsing (unit tested)

    nonisolated static func parseITunesCandidates(from data: Data) -> [NativeTitleCandidate] {
        guard let response = try? JSONDecoder().decode(ITunesSearchResponse.self, from: data) else {
            return []
        }
        return (response.results ?? []).compactMap { song in
            guard let title = song.trackName?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else {
                return nil
            }
            return NativeTitleCandidate(title: title, artist: song.artistName ?? "", durationMs: song.trackTimeMillis)
        }
    }

    nonisolated static func parseDeezerCandidates(from data: Data) -> [NativeTitleCandidate] {
        guard let response = try? JSONDecoder().decode(DeezerSearchResponse.self, from: data) else {
            return []
        }
        return (response.data ?? []).compactMap { track in
            guard let title = track.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else {
                return nil
            }
            return NativeTitleCandidate(
                title: title,
                artist: track.artist?.name ?? "",
                // Deezer reports whole seconds.
                durationMs: track.duration.map { $0 * 1_000 }
            )
        }
    }

    nonisolated static func parseDeezerArtists(from data: Data) -> [DeezerArtistRef] {
        guard let response = try? JSONDecoder().decode(DeezerArtistSearchResponse.self, from: data) else {
            return []
        }
        return (response.data ?? []).compactMap { artist in
            guard let id = artist.id, let name = artist.name, !name.isEmpty else {
                return nil
            }
            return DeezerArtistRef(id: id, name: name)
        }
    }

    // MARK: - Candidate scoring

    private nonisolated static func outcome(
        for track: TrackInfo,
        candidates: [NativeTitleCandidate],
        maximumIndex: Int,
        maximumDurationDifferenceMs: Int = 3_000
    ) -> ProviderOutcome {
        let considered = Array(candidates.prefix(maximumIndex + 1))
        // The storefront's best hit can already be the title Spotify shows; then
        // nothing is being romanized and guessing a "native" title would pick a
        // different song by the same artist.
        if confirmsExistingTitle(
            for: track,
            candidates: considered,
            maximumDurationDifferenceMs: maximumDurationDifferenceMs
        ) {
            return .titleIsAlreadyNative
        }
        if let best = bestCandidate(
            for: track,
            candidates: considered,
            maximumDurationDifferenceMs: maximumDurationDifferenceMs
        ) {
            return .native(best)
        }
        return .inconclusive
    }

    /// True when the storefront lists this very title at (about) this length, so
    /// the title Spotify shows is already the native one. Without this check a
    /// latin title like "arrow" would fall through to the artist's other songs
    /// and pick a different track that merely has a similar length.
    nonisolated static func confirmsExistingTitle(
        for track: TrackInfo,
        candidates: [NativeTitleCandidate],
        maximumDurationDifferenceMs: Int = 3_000
    ) -> Bool {
        guard track.durationMs > 0, track.durationMs < maximumTrackDurationMs else {
            return false
        }
        let requested = normalizedText(coreTitle(track.title))
        guard !requested.isEmpty,
              // Only the best hit counts: an exact title further down the list is
              // just another release of the same song.
              let candidate = candidates.first,
              let candidateMs = candidate.durationMs,
              candidateMs > 0,
              abs(candidateMs - track.durationMs) <= maximumDurationDifferenceMs
        else {
            return false
        }

        let title = normalizedText(coreTitle(candidate.title))
        guard !title.isEmpty else {
            return false
        }
        return artistSimilarity(requested, title) >= 0.8
    }

    /// Picks the storefront entry whose script-native title should replace the
    /// romanized one. Returns `nil` when nothing is trustworthy enough.
    nonisolated static func bestCandidate(
        for track: TrackInfo,
        candidates: [NativeTitleCandidate],
        maximumDurationDifferenceMs: Int = 3_000
    ) -> NativeTitleCandidate? {
        guard track.durationMs > 0, track.durationMs < maximumTrackDurationMs else {
            return nil
        }

        var best: (candidate: NativeTitleCandidate, score: Double)?

        for (index, candidate) in candidates.enumerated() {
            let title = candidate.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty,
                  // The soundtrack qualifier can be Japanese while the song title
                  // is not ("Lemon(「アンナチュラル」より) [inst version]"), so only
                  // the part outside brackets counts.
                  containsCJK(coreTitle(title)),
                  !isNonLyricTitle(title),
                  let candidateMs = candidate.durationMs,
                  candidateMs > 0
            else {
                continue
            }

            let difference = abs(candidateMs - track.durationMs)
            guard difference <= maximumDurationDifferenceMs else {
                // A different length is a different recording; never use it.
                continue
            }
            let durationScore: Double
            switch difference {
            case ...400:
                durationScore = 3
            case ...1_600:
                durationScore = 2
            default:
                durationScore = 1
            }

            // +1: the candidate already brought a native-script title.
            var score = durationScore + 1
            let artistScore = artistSimilarity(track.artists, candidate.artist)
            if artistScore >= 0.8 {
                score += 2
            } else if artistScore >= 0.5 {
                score += 1
            }
            // Storefronts rank by relevance; nudge earlier entries up, but keep
            // long candidate lists from drowning the duration signal.
            score += index == 0 ? 1 : -0.05 * Double(min(index, 10))

            if best == nil || score > best!.score {
                best = (candidate, score)
            }
        }

        guard let best, best.score >= 2.5 else {
            return nil
        }
        return best.candidate
    }

    /// True when the title is Latin-only, i.e. Spotify may be showing a
    /// romanized or translated transcription of a CJK title.
    nonisolated static func needsNativeTitle(_ title: String) -> Bool {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !containsCJK(trimmed) else {
            return false
        }
        return trimmed.unicodeScalars.contains { scalar in
            scalar.value < 0x0250 && CharacterSet.letters.contains(scalar)
        }
    }

    nonisolated static func containsCJK(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x1100...0x11FF, 0x3040...0x30FF, 0x3400...0x4DBF,
                 0x4E00...0x9FFF, 0xAC00...0xD7AF, 0xF900...0xFAFF:
                return true
            default:
                return false
            }
        }
    }

    /// Title with bracketed qualifiers removed: "夜に駆ける (Piano Ver.)" → 夜に駆ける.
    nonisolated static func coreTitle(_ title: String) -> String {
        var scalars: [UnicodeScalar] = []
        var depth = 0
        for scalar in title.unicodeScalars {
            switch scalar {
            case "(", "[", "（", "【", "〔", "〈", "《", "「", "『":
                depth += 1
            case ")", "]", "）", "】", "〕", "〉", "》", "」", "』":
                depth = max(0, depth - 1)
            default:
                if depth == 0 {
                    scalars.append(scalar)
                }
            }
        }
        return String(String.UnicodeScalarView(scalars))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Instrumental and karaoke entries have the right length but no lyrics.
    nonisolated static func isNonLyricTitle(_ title: String) -> Bool {
        let lowered = title.lowercased()
        let markers = [
            "instrumental", "karaoke", "off vocal", "off-vocal", "inst version",
            "[inst", "(inst", "カラオケ", "インスト", "伴奏", "纯音乐", "純音樂",
        ]
        return markers.contains { lowered.contains($0) }
    }

    nonisolated static func artistSimilarity(_ lhs: String, _ rhs: String) -> Double {
        let left = normalizedText(lhs)
        let right = normalizedText(rhs)
        guard !left.isEmpty, !right.isEmpty else {
            return 0
        }
        if left == right {
            return 1
        }
        if left.contains(right) || right.contains(left) {
            return 0.85
        }
        return diceCoefficient(left, right)
    }

    nonisolated static func normalizedText(_ text: String) -> String {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        let scalars = folded.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
        return String(String.UnicodeScalarView(scalars))
    }

    nonisolated static func diceCoefficient(_ lhs: String, _ rhs: String) -> Double {
        let left = Array(lhs)
        let right = Array(rhs)
        guard left.count > 1, right.count > 1 else {
            return left == right ? 1 : 0
        }

        var counts: [String: Int] = [:]
        for index in 0..<(left.count - 1) {
            counts[String(left[index...index + 1]), default: 0] += 1
        }

        var overlap = 0
        for index in 0..<(right.count - 1) {
            let pair = String(right[index...index + 1])
            if let count = counts[pair], count > 0 {
                counts[pair] = count - 1
                overlap += 1
            }
        }

        return 2 * Double(overlap) / Double((left.count - 1) + (right.count - 1))
    }
}

private struct ITunesSearchResponse: Decodable {
    var results: [ITunesSong]?
}

private struct ITunesSong: Decodable {
    var trackName: String?
    var artistName: String?
    var trackTimeMillis: Int?
}

private struct DeezerSearchResponse: Decodable {
    var data: [DeezerTrack]?
}

private struct DeezerTrack: Decodable {
    var title: String?
    var duration: Int?
    var artist: DeezerArtist?
}

private struct DeezerArtist: Decodable {
    var id: Int?
    var name: String?
}

private struct DeezerArtistSearchResponse: Decodable {
    var data: [DeezerArtist]?
}
