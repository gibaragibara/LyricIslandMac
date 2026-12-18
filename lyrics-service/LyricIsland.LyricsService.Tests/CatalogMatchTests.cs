using Lyricify.Lyrics.Models;
using Lyricify.Lyrics.Searchers;
using Lyricify.Lyrics.Searchers.Helpers;
using Xunit;

namespace LyricIsland.LyricsService.Tests;

public class CatalogMatchTests
{
    [Fact]
    public async Task RetriesWithPrimaryArtistWhenGuestCreditIsLocalized()
    {
        var track = new TrackMultiArtistMetadata
        {
            Title = "マルゲリータ ＋ アイナ・ジ・エンド",
            Artists = ["米津玄師", "AiNA THE END"],
            Album = "LOST CORNER",
            DurationMs = 183120,
        };
        var wrong = new NeteaseSearchResult("死神", ["米津玄師"], "Pale Blue", null, 180709, "1");
        var correct = new NeteaseSearchResult(track.Title, ["米津玄師", "アイナ・ジ・エンド"],
            track.Album, null, 183120, "2");
        var searcher = new StubSearcher(query => query.Contains("AiNA") ? [wrong] : [correct]);

        Assert.Equal(CompareHelper.MatchType.Low, CompareHelper.CompareTrack(track, wrong));
        Assert.Same(correct, await LyricProviderFacade.FindMatchAsync(searcher, track));
        Assert.Equal("米津玄師, AiNA THE END", track.Artist);
        Assert.Equal(2, searcher.Calls);
    }

    [Fact]
    public async Task RejectsUnrelatedTitleEvenWithIdenticalArtistAlbumAndDuration()
    {
        var track = new TrackMultiArtistMetadata
        {
            Title = "Daybreak", Artists = ["North"], Album = "Seasons", DurationMs = 200000,
        };
        var wrong = new NeteaseSearchResult("Midnight", ["North"], "Seasons", null, 200000, "1");
        var searcher = new StubSearcher(_ => [wrong]);

        Assert.Null(await LyricProviderFacade.FindMatchAsync(searcher, track));
    }

    [Fact]
    public async Task KeepsValidLowerRankedCandidateWithoutAnotherQuery()
    {
        var track = new TrackMultiArtistMetadata
        {
            Title = "Daybreak", Artists = ["North", "East"], Album = "Seasons", DurationMs = 200000,
        };
        var wrong = new NeteaseSearchResult("Midnight", ["North", "East"], "Seasons", null, 200000, "1");
        var correct = new NeteaseSearchResult("Daybreak", ["North"], "Single", null, 203000, "2");
        var searcher = new StubSearcher(_ => [wrong, correct]);

        Assert.Same(correct, await LyricProviderFacade.FindMatchAsync(searcher, track));
        Assert.Equal(1, searcher.Calls);
    }

    private sealed class StubSearcher(Func<string, List<ISearchResult>> lookup) : NeteaseSearcher
    {
        public int Calls { get; private set; }

        public override Task<List<ISearchResult>?> SearchForResults(string searchString)
        {
            Calls++;
            return Task.FromResult<List<ISearchResult>?>(lookup(searchString));
        }
    }
}
