import Foundation
import Testing
@testable import MTVCore

struct LibraryDeduplicationTests {
  @Test func deduplicatesSeriesSharingCanonicalTMDBIdentityAndPrefersLocalizedPoster() {
    let epDirA = MediaItem(
      id: "/nas/ShowA/E01.mkv", title: "Ep 1",
      localMetadata: LocalMediaMetadata(seriesTitle: "WataMote", seriesRoot: "/nas/ShowA", season: 1, episode: 1, hasSidecar: false)
    )
    let epDirB = MediaItem(
      id: "/nas/ShowB/E01.mkv", title: "Ep 1 Dub",
      localMetadata: LocalMediaMetadata(seriesTitle: "WataMote", seriesRoot: "/nas/ShowB", season: 1, episode: 1, hasSidecar: false)
    )
    let epDirC = MediaItem(
      id: "/nas/ShowC/E02.mkv", title: "Ep 2",
      localMetadata: LocalMediaMetadata(seriesTitle: "丧女", seriesRoot: "/nas/ShowC", season: 1, episode: 2, hasSidecar: false)
    )
    let tvmazeCandidate = MetadataCandidate(
      provider: .tvmaze, externalID: 8255, kind: .series, title: "WataMote", year: 2013,
      overview: "English", poster: "https://static.tvmaze.com/uploads/images/medium_portrait/29/74613.jpg"
    )
    let tmdbCandidate = MetadataCandidate(
      provider: .tmdb, externalID: 61755, kind: .series, title: "我不受欢迎，怎么想都是你们的错！", year: 2013,
      overview: "中文简介", poster: "https://image.tmdb.org/t/p/w500/4yRrVMyBsDeejiv58qwxe2A6eqO.jpg"
    )
    let idA = "mtv:series:" + LibraryCatalog.seriesIdentity(epDirA)!
    let idB = "mtv:series:" + LibraryCatalog.seriesIdentity(epDirB)!
    let idC = "mtv:series:" + LibraryCatalog.seriesIdentity(epDirC)!
    let records: [String: MetadataMatch] = [
      idA: MetadataMatch(targetID: idA, candidate: tvmazeCandidate, selectedAt: Date(), origin: .automatic),
      idB: MetadataMatch(targetID: idB, candidate: tvmazeCandidate, selectedAt: Date(), origin: .automatic),
      idC: MetadataMatch(targetID: idC, candidate: tmdbCandidate, selectedAt: Date(), origin: .automatic),
    ]
    let localized: [Int: MetadataCandidate] = [8255: tmdbCandidate]
    let enriched = MetadataStore.apply(records, to: [epDirA, epDirB, epDirC], localizedSeries: localized)
    let catalog = LibraryCatalog.build(enriched)

    #expect(catalog.root.count == 1)
    #expect(catalog.root[0].title == "我不受欢迎，怎么想都是你们的错！")
    #expect(catalog.root[0].poster == tmdbCandidate.poster)
    let episodes = catalog.displayedChildren(of: catalog.root[0])
    #expect(episodes.count == 2)
    #expect(episodes[0].kind == .versions)
    #expect(episodes[1].id == epDirC.id)
  }

  @Test func unmatchedSeriesInDifferentFoldersAreNotMerged() {
    let a = MediaItem(id: "/nas/Dir1/S01E01.mkv", title: "A1",
      localMetadata: LocalMediaMetadata(seriesTitle: "Unknown", seriesRoot: "/nas/Dir1", season: 1, episode: 1))
    let b = MediaItem(id: "/nas/Dir2/S01E01.mkv", title: "B1",
      localMetadata: LocalMediaMetadata(seriesTitle: "Unknown", seriesRoot: "/nas/Dir2", season: 1, episode: 1))
    let catalog = LibraryCatalog.build([a, b])
    #expect(catalog.root.count == 2)
  }
}
