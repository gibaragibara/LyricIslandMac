import Foundation
import Testing
@testable import LyricIslandMac

@Test func playingLineFromSpotifastMapsTrackAndProgress() throws {
    let line = "playing\t晴天\t周杰伦\t叶惠美\t65000\t269000\t40\toff\toff\thttps://i.scdn.co/image/cover\tyes\tSpotifast\n"

    let parsed = try SpotifastPlaybackClient.parse(line)
    let snapshot = try #require(parsed)

    #expect(snapshot.isPlaying)
    #expect(snapshot.progressMs == 65_000)
    #expect(snapshot.track.title == "晴天")
    #expect(snapshot.track.artists == "周杰伦")
    #expect(snapshot.track.album == "叶惠美")
    #expect(snapshot.track.durationMs == 269_000)
    #expect(snapshot.track.artworkURL == "https://i.scdn.co/image/cover")
}

@Test func pausedLineWithoutArtworkReportsNotPlaying() throws {
    let line = "paused\tTitle\tArtist\tAlbum\t1000\t200000\t40\toff\toff\t\tno\tSpotifast"

    let parsed = try SpotifastPlaybackClient.parse(line)
    let snapshot = try #require(parsed)

    #expect(!snapshot.isPlaying)
    #expect(snapshot.track.artworkURL == nil)
}

@Test func stoppedLineMeansSpotifastHasNoTrack() throws {
    let parsed = try SpotifastPlaybackClient.parse("stopped\n")

    #expect(parsed == nil)
}

@Test func truncatedLineIsRejected() {
    #expect(throws: SpotifastPlaybackError.self) {
        _ = try SpotifastPlaybackClient.parse("playing\tTitle\tArtist")
    }
}

@Test func sameTrackKeepsItsIdentityWhenPausedAndResumed() throws {
    let playing = try SpotifastPlaybackClient.parse(
        "playing\tTitle\tArtist\tAlbum\t1000\t200000\t40\toff\toff\t\tno\tSpotifast"
    )
    let paused = try SpotifastPlaybackClient.parse(
        "paused\tTitle\tArtist\tAlbum\t9000\t200000\t40\toff\toff\t\tno\tSpotifast"
    )

    #expect(playing?.track.id == paused?.track.id)
}
