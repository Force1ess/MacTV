import Foundation
import MTVCore
import SwiftUI

struct DetailSeasonGroup: Identifiable, Equatable {
  let id: String
  let title: String
  let episodes: [MediaItem]
}

@MainActor final class DetailCollectionShelf: ObservableObject {
  enum FocusRegion: Equatable {
    case actions
    case seasons
    case episodes
  }

  @Published private(set) var groups: [DetailSeasonGroup] = []
  @Published var selectedGroupIndex = 0
  @Published var focusedRegion: FocusRegion = .actions
  @Published var focusedEpisodeIndex = 0
  @Published private(set) var loading = false
  @Published private(set) var headerTitle = "选集"
  @Published private(set) var seriesItem: MediaItem?

  private var loadGeneration = UUID()
  private var loadTask: Task<Void, Never>?

  var currentEpisodes: [MediaItem] {
    guard groups.indices.contains(selectedGroupIndex) else { return [] }
    return groups[selectedGroupIndex].episodes
  }

  var hasMultipleSeasons: Bool { groups.count > 1 }
  var hasShelfItems: Bool { !currentEpisodes.isEmpty && (currentEpisodes.count > 1 || groups.count > 1) }

  func reset() {
    loadGeneration = UUID()
    loadTask?.cancel()
    loadTask = nil
    groups = []
    selectedGroupIndex = 0
    focusedRegion = .actions
    focusedEpisodeIndex = 0
    loading = false
    headerTitle = "选集"
    seriesItem = nil
  }

  /// Resolves the best episode to represent a local collection when clicking a Series/Season/Versions card,
  /// preferring the most recently watched episode (or the first episode if none watched yet).
  static func preferredEpisode(
    for collection: MediaItem,
    catalog: LibraryCatalog,
    resumeStore: PlaybackResumeStore
  ) -> MediaItem? {
    let leaves: [MediaItem]
    if collection.kind == .series || collection.kind == .season {
      leaves = catalog.displayedChildren(of: collection).flatMap { child -> [MediaItem] in
        child.isLibraryCollection ? catalog.playableFiles(of: child) : [child]
      }
    } else {
      leaves = catalog.playableFiles(of: collection)
    }
    guard !leaves.isEmpty else { return nil }
    var latestWatched: (item: MediaItem, date: Date)?
    for ep in leaves {
      if let rec = resumeStore.record(for: ep.id, source: ep.source),
        let date = rec.updatedAt {
        if latestWatched == nil || date > latestWatched!.date {
          latestWatched = (ep, date)
        }
      }
    }
    if let latestWatched {
      // If the user finished >=95% of this episode, automatically highlight the next episode if available.
      if let rec = resumeStore.record(for: latestWatched.item.id, source: latestWatched.item.source),
        let dur = rec.duration, dur > 0, rec.position / dur >= 0.95,
        let idx = leaves.firstIndex(where: { $0.id == latestWatched.item.id }),
        idx + 1 < leaves.count {
        return leaves[idx + 1]
      }
      return latestWatched.item
    }
    return leaves.first
  }

  func configure(
    for item: MediaItem,
    catalog: LibraryCatalog,
    plugin: PluginRecord?,
    sessionAccess: PluginClient.SessionAccess,
    fallbackSiblings: [MediaItem] = [],
    fallbackTitle: String = "播放列表"
  ) {
    loadGeneration = UUID()
    loadTask?.cancel()
    loadTask = nil
    focusedRegion = .actions
    loading = false
    seriesItem = nil

    if item.source == "local" {
      configureLocal(for: item, catalog: catalog)
      return
    }

    groups = []
    selectedGroupIndex = 0
    focusedEpisodeIndex = 0
    headerTitle = "选集"

    guard let plugin,
      item.source == plugin.id,
      let collectionRef = item.collectionReference,
      !collectionRef.isEmpty,
      plugin.manifest.capabilities.contains("folders")
    else { return }

    let generation = loadGeneration
    loading = true
    let currentRef = item.reference ?? item.id
    loadTask = Task { [weak self] in
      do {
        var collected: [MediaItem] = []
        var page: String? = nil
        for _ in 0..<3 {
          try Task.checkCancellation()
          var input: [String: String] = ["folder": collectionRef]
          if let page { input["page"] = page }
          let data = try await PluginClient.execute(plugin, action: "browse", input: input, sessionAccess: sessionAccess)
          try Task.checkCancellation()
          let decoded = try JSONDecoder().decode(PluginPage.self, from: data)
          let normalized = try PluginContentValidator.normalize(decoded.items, manifest: plugin.manifest)
          collected.append(contentsOf: normalized)
          if let next = decoded.next, !next.isEmpty, collected.count < 120 {
            page = next
          } else {
            break
          }
        }
        guard let self, self.loadGeneration == generation else { return }
        self.loading = false
        let siblingGroup: DetailSeasonGroup? = fallbackSiblings.count > 1
          ? DetailSeasonGroup(id: "siblings", title: fallbackTitle, episodes: fallbackSiblings)
          : nil
        if collected.count > 1 {
          let partsWithCollection = collected.map { part -> MediaItem in
            var copy = part
            if copy.collectionReference == nil { copy.collectionReference = collectionRef }
            return copy
          }
          let partGroup = DetailSeasonGroup(id: collectionRef, title: "分 P", episodes: partsWithCollection)
          self.headerTitle = "选集"
          self.groups = siblingGroup != nil ? [partGroup, siblingGroup!] : [partGroup]
          self.selectedGroupIndex = 0
          self.focusedEpisodeIndex = partsWithCollection.firstIndex(where: {
            $0.reference == currentRef || $0.id == item.id
          }) ?? 0
        } else if let siblingGroup {
          self.headerTitle = fallbackTitle
          self.groups = [siblingGroup]
          self.selectedGroupIndex = 0
          self.focusedEpisodeIndex = fallbackSiblings.firstIndex(where: {
            $0.id == item.id || ($0.reference != nil && $0.reference == currentRef)
          }) ?? 0
        } else {
          self.groups = []
        }
      } catch {
        guard let self, self.loadGeneration == generation else { return }
        self.loading = false
        if fallbackSiblings.count > 1 {
          self.headerTitle = fallbackTitle
          self.groups = [DetailSeasonGroup(id: "siblings", title: fallbackTitle, episodes: fallbackSiblings)]
          self.selectedGroupIndex = 0
          self.focusedEpisodeIndex = fallbackSiblings.firstIndex(where: {
            $0.id == item.id || ($0.reference != nil && $0.reference == currentRef)
          }) ?? 0
        }
      }
    }
  }

  func configureGroups(for item: MediaItem, groups newGroups: [DetailSeasonGroup], title: String = "选集") {
    loadGeneration = UUID()
    loadTask?.cancel()
    loadTask = nil
    loading = false
    seriesItem = nil
    let valid = newGroups.filter { !$0.episodes.isEmpty }
    guard !valid.isEmpty else {
      groups = []
      selectedGroupIndex = 0
      focusedEpisodeIndex = 0
      return
    }
    headerTitle = title
    groups = valid
    selectedGroupIndex = 0
    focusedEpisodeIndex = 0
    for (gIdx, grp) in valid.enumerated() {
      if let eIdx = grp.episodes.firstIndex(where: { $0.id == item.id || ($0.reference != nil && $0.reference == item.reference) }) {
        selectedGroupIndex = gIdx
        focusedEpisodeIndex = eIdx
        break
      }
    }
    focusedRegion = .episodes
  }

  func configureSiblings(for item: MediaItem, siblings: [MediaItem], title: String = "选集") {
    loadGeneration = UUID()
    loadTask?.cancel()
    loadTask = nil
    loading = false
    seriesItem = nil
    guard siblings.count > 1 else {
      groups = []
      selectedGroupIndex = 0
      focusedEpisodeIndex = 0
      return
    }
    headerTitle = title
    groups = [DetailSeasonGroup(id: "siblings", title: title, episodes: siblings)]
    selectedGroupIndex = 0
    focusedEpisodeIndex = siblings.firstIndex(where: { $0.id == item.id || ($0.reference != nil && $0.reference == item.reference) }) ?? 0
  }

  func selectGroup(_ index: Int) {
    guard groups.indices.contains(index) else { return }
    selectedGroupIndex = index
    focusedEpisodeIndex = min(focusedEpisodeIndex, max(0, currentEpisodes.count - 1))
  }

  func focusPlayingEpisode(_ item: MediaItem?) {
    guard let item else { return }
    for (gIdx, group) in groups.enumerated() {
      if let eIdx = group.episodes.firstIndex(where: { $0.id == item.id || ($0.reference != nil && $0.reference == item.reference) }) {
        selectedGroupIndex = gIdx
        focusedEpisodeIndex = eIdx
        focusedRegion = .episodes
        return
      }
    }
    focusedRegion = .episodes
  }

  private func configureLocal(for item: MediaItem, catalog: LibraryCatalog) {
    // 1. Locate owning series or versions collection in catalog.
    if let ownerSeries = findOwningSeries(for: item, catalog: catalog) {
      seriesItem = ownerSeries
      let direct = catalog.children[ownerSeries.id] ?? []
      let seasonNodes = direct.filter { $0.kind == .season }
      var built: [DetailSeasonGroup] = []
      if !seasonNodes.isEmpty {
        for season in seasonNodes {
          let eps = formatEpisodes(catalog.children[season.id] ?? [], catalog: catalog)
          if !eps.isEmpty {
            built.append(DetailSeasonGroup(id: season.id, title: season.title, episodes: eps))
          }
        }
      } else {
        let eps = formatEpisodes(catalog.displayedChildren(of: ownerSeries), catalog: catalog)
        if !eps.isEmpty {
          built.append(DetailSeasonGroup(id: ownerSeries.id, title: ownerSeries.title, episodes: eps))
        }
      }
      headerTitle = "选集"
      groups = built
      if let groupIdx = built.firstIndex(where: { $0.episodes.contains(where: { $0.id == item.id }) }) {
        selectedGroupIndex = groupIdx
        focusedEpisodeIndex = built[groupIdx].episodes.firstIndex(where: { $0.id == item.id }) ?? 0
      } else {
        selectedGroupIndex = 0
        focusedEpisodeIndex = 0
      }
      return
    }

    if let ownerVersions = findOwningVersions(for: item, catalog: catalog) {
      seriesItem = ownerVersions
      let versions = catalog.children[ownerVersions.id] ?? []
      headerTitle = "版本"
      groups = versions.count > 1 ? [DetailSeasonGroup(id: ownerVersions.id, title: "版本", episodes: versions)] : []
      selectedGroupIndex = 0
      focusedEpisodeIndex = versions.firstIndex(where: { $0.id == item.id }) ?? 0
      return
    }

    groups = []
    selectedGroupIndex = 0
    focusedEpisodeIndex = 0
  }

  private func formatEpisodes(_ items: [MediaItem], catalog: LibraryCatalog) -> [MediaItem] {
    items.flatMap { entry -> [MediaItem] in
      if entry.kind == .versions {
        return catalog.children[entry.id] ?? [entry]
      }
      return [entry]
    }.map { original in
      var copy = original
      if let s = copy.localMetadata?.season, let e = copy.localMetadata?.episode {
        let code = String(format: "S%02dE%02d", s, e)
        if !copy.subtitle.contains(code) {
          copy.subtitle = copy.subtitle.isEmpty ? code : "\(code) · \(copy.subtitle)"
        }
      }
      return copy
    }
  }

  private func findOwningSeries(for item: MediaItem, catalog: LibraryCatalog) -> MediaItem? {
    if item.kind == .series, catalog.children[item.id] != nil { return item }
    for root in catalog.root where root.kind == .series {
      if root.id == item.id { return root }
      let direct = catalog.children[root.id] ?? []
      if direct.contains(where: { $0.id == item.id }) { return root }
      for child in direct {
        let nested = catalog.children[child.id] ?? []
        if nested.contains(where: { $0.id == item.id }) { return root }
        for grand in nested where grand.kind == .versions {
          if (catalog.children[grand.id] ?? []).contains(where: { $0.id == item.id }) { return root }
        }
      }
    }
    return nil
  }

  private func findOwningVersions(for item: MediaItem, catalog: LibraryCatalog) -> MediaItem? {
    if item.kind == .versions, catalog.children[item.id] != nil { return item }
    for root in catalog.root where root.kind == .versions {
      if (catalog.children[root.id] ?? []).contains(where: { $0.id == item.id }) { return root }
    }
    return nil
  }

  func selectSeason(_ index: Int, currentItemID: String) {
    guard groups.indices.contains(index) else { return }
    selectedGroupIndex = index
    let eps = groups[index].episodes
    focusedEpisodeIndex = eps.firstIndex(where: { $0.id == currentItemID }) ?? 0
  }

  func syncCurrentItem(_ item: MediaItem) {
    for (gIdx, group) in groups.enumerated() {
      if let eIdx = group.episodes.firstIndex(where: { $0.id == item.id || ($0.reference != nil && $0.reference == item.reference) }) {
        selectedGroupIndex = gIdx
        focusedEpisodeIndex = eIdx
        return
      }
    }
  }
}

struct DetailCollectionShelfView: View {
  @ObservedObject var model: AppModel
  @ObservedObject var shelf: DetailCollectionShelf
  let currentItem: MediaItem
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    if shelf.hasShelfItems || shelf.loading {
      VStack(alignment: .leading, spacing: 14) {
        HStack(spacing: 12) {
          Text(LT(shelf.headerTitle))
            .font(.system(size: 20, weight: .bold))
            .foregroundStyle(.white)
          if shelf.loading {
            ProgressView().controlSize(.small)
          } else {
            Text(L("共 \(shelf.currentEpisodes.count) 集"))
              .font(.system(size: 14, weight: .medium))
              .foregroundStyle(.white.opacity(0.6))
          }
          if shelf.hasMultipleSeasons {
            ScrollView(.horizontal, showsIndicators: false) {
              HStack(spacing: 8) {
                ForEach(Array(shelf.groups.enumerated()), id: \.element.id) { idx, group in
                  let active = shelf.selectedGroupIndex == idx
                  let focused = shelf.focusedRegion == .seasons && shelf.selectedGroupIndex == idx
                  Button {
                    shelf.focusedRegion = .seasons
                    shelf.selectSeason(idx, currentItemID: currentItem.id)
                  } label: {
                    Text(group.title)
                      .font(.system(size: 14, weight: active || focused ? .semibold : .medium))
                      .foregroundStyle(focused ? Color.black : (active ? Color.white : Color.white.opacity(0.65)))
                      .padding(.horizontal, 14).padding(.vertical, 6)
                      .background(
                        focused ? Color.white : (active ? Color.white.opacity(0.20) : Color.white.opacity(0.08)),
                        in: Capsule()
                      )
                  }
                  .buttonStyle(.plain)
                  .focusable(false)
                  .tvPointerFocus {
                    shelf.focusedRegion = .seasons
                    shelf.selectSeason(idx, currentItemID: currentItem.id)
                  }
                }
              }
            }
          }
          Spacer(minLength: 0)
        }

        if !shelf.currentEpisodes.isEmpty {
          ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
              HStack(alignment: .top, spacing: 16) {
                ForEach(Array(shelf.currentEpisodes.enumerated()), id: \.element.id) { idx, episode in
                  let isCurrent = episode.id == currentItem.id
                    || (episode.reference != nil && episode.reference == currentItem.reference)
                  let isFocused = shelf.focusedRegion == .episodes && shelf.focusedEpisodeIndex == idx
                  let progress = episodeProgress(episode)
                  Button {
                    shelf.focusedRegion = .episodes
                    shelf.focusedEpisodeIndex = idx
                    model.playFromDetailShelf(episode)
                  } label: {
                    VStack(alignment: .leading, spacing: 7) {
                      ZStack(alignment: .bottom) {
                        Artwork(
                          address: episode.poster,
                          fallbackAddress: episode.localMetadata?.seriesPoster ?? currentItem.localMetadata?.seriesPoster ?? currentItem.poster,
                          placeholder: "film",
                          videoURL: episode.source == "local" && episode.localMetadata?.sourceReachable != false
                            ? episode.url.flatMap(URL.init(string:)) : nil
                        )
                        .frame(width: 214, height: 120)
                        .clipped()

                        LinearGradient(
                          colors: [.clear, .black.opacity(0.55)],
                          startPoint: .center, endPoint: .bottom
                        )

                        if let progress {
                          GeometryReader { geo in
                            ZStack(alignment: .leading) {
                              Capsule().fill(.white.opacity(0.28)).frame(height: 3.5)
                              Capsule().fill(Color.white).frame(width: geo.size.width * progress, height: 3.5)
                            }
                          }
                          .frame(height: 3.5)
                          .padding(.horizontal, 8)
                          .padding(.bottom, 6)
                        }
                      }
                      .frame(width: 214, height: 120)
                      .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                      .overlay(alignment: .topLeading) {
                        if isCurrent {
                          Text(L("当前"))
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(.white.opacity(0.94), in: Capsule())
                            .padding(8)
                        }
                      }
                      .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                          .strokeBorder(isFocused ? Color.white : (isCurrent ? Color.white.opacity(0.45) : Color.white.opacity(0.12)), lineWidth: isFocused ? 3 : 1)
                      )
                      .shadow(color: .black.opacity(isFocused ? 0.45 : 0.2), radius: isFocused ? 14 : 6, y: 4)

                      VStack(alignment: .leading, spacing: 2) {
                        Text(episode.title)
                          .font(.system(size: 14, weight: isFocused || isCurrent ? .semibold : .medium))
                          .foregroundStyle(isFocused || isCurrent ? .white : .white.opacity(0.84))
                          .lineLimit(1)
                        if !episode.subtitle.isEmpty {
                          Text(episode.subtitle)
                            .font(.system(size: 12))
                            .foregroundStyle(.white.opacity(0.55))
                            .lineLimit(1)
                        }
                      }
                      .padding(.horizontal, 2)
                    }
                    .frame(width: 214)
                    .scaleEffect(isFocused && !reduceMotion ? 1.045 : 1)
                    .animation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.84), value: isFocused)
                  }
                  .buttonStyle(.plain)
                  .focusable(false)
                  .tvPointerFocus {
                    shelf.focusedRegion = .episodes
                    shelf.focusedEpisodeIndex = idx
                  }
                  .id(idx)
                }
              }
              .padding(.horizontal, 4)
              .padding(.vertical, 8)
            }
            .onAppear {
              proxy.scrollTo(shelf.focusedEpisodeIndex, anchor: .center)
            }
            .onChange(of: shelf.focusedEpisodeIndex) { _, idx in
              withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                proxy.scrollTo(idx, anchor: .center)
              }
            }
          }
        }
      }
      .padding(.top, 4)
    }
  }

  private func episodeProgress(_ item: MediaItem) -> CGFloat? {
    guard let rec = model.resumeRecord(for: item), let dur = rec.duration, dur > 0, rec.resumablePosition > 0 else { return nil }
    let ratio = rec.position / dur
    guard ratio > 0.01 && ratio < 0.98 else { return nil }
    return CGFloat(min(1, max(0, ratio)))
  }
}


struct PlayerEpisodesPanel: View {
  @ObservedObject var model: AppModel
  @ObservedObject var shelf: DetailCollectionShelf

  init(model: AppModel) {
    self.model = model
    self.shelf = model.detailShelf
  }

  private func primaryLine(_ item: MediaItem, index: Int) -> String {
    if let ep = item.localMetadata?.episode {
      return "第 \(ep) 集"
    }
    if shelf.groups.indices.contains(shelf.selectedGroupIndex), shelf.groups[shelf.selectedGroupIndex].title == "分 P" {
      return "P\(index + 1)"
    }
    if item.source == "mtv.iptv" || item.source == "mtv.youtube" {
      return item.title
    }
    if item.source == "mtv.bilibili" {
      return item.subtitle.isEmpty ? "第 \(index + 1) 条" : String(format: "%02d · %@", index + 1, item.subtitle)
    }
    return "第 \(index + 1) 集"
  }

  private func secondaryFilename(_ item: MediaItem) -> String {
    if item.source == "mtv.iptv" || item.source == "mtv.youtube" {
      return item.subtitle.isEmpty ? item.overview : item.subtitle
    }
    if item.source == "local", let raw = item.url, let url = URL(string: raw) {
      let name = url.lastPathComponent.removingPercentEncoding ?? url.lastPathComponent
      if !name.isEmpty { return name }
    }
    return item.title
  }

  private func isCurrent(_ item: MediaItem) -> Bool {
    guard let playing = model.playingItem else { return false }
    if playing.id == item.id { return true }
    if let r1 = playing.reference, let r2 = item.reference, r1 == r2 { return true }
    return false
  }

  private func progressRatio(_ item: MediaItem) -> CGFloat? {
    guard let rec = model.resumeRecord(for: item), let dur = rec.duration, dur > 0, rec.resumablePosition > 0 else { return nil }
    let r = rec.position / dur
    guard r > 0.01 && r < 0.98 else { return nil }
    return CGFloat(min(1, max(0, r)))
  }

  private var backdropScrim: some View {
    LinearGradient(
      colors: [.clear, .clear, .black.opacity(0.35), .black.opacity(0.72)],
      startPoint: .leading,
      endPoint: .trailing
    )
    .ignoresSafeArea()
    .allowsHitTesting(false)
  }

  private var drawerHeader: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(alignment: .firstTextBaseline, spacing: 10) {
        Label(LT(shelf.headerTitle), systemImage: "list.bullet.rectangle")
          .font(.system(size: 22, weight: .bold))
        Spacer()
        Text("\(shelf.currentEpisodes.count) 项")
          .font(.system(size: 13, weight: .semibold))
          .foregroundStyle(.white.opacity(0.62))
      }
      if let title = shelf.seriesItem?.title ?? model.playingItem?.title {
        Text(title)
          .font(.system(size: 14, weight: .medium))
          .foregroundStyle(.white.opacity(0.68))
          .lineLimit(1)
      }
    }
  }

  @ViewBuilder
  private var seasonTabs: some View {
    if shelf.hasMultipleSeasons {
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 8) {
          ForEach(Array(shelf.groups.enumerated()), id: \.element.id) { idx, group in
            seasonTabButton(idx: idx, group: group)
          }
        }
      }
    }
  }

  private func seasonTabButton(idx: Int, group: DetailSeasonGroup) -> some View {
    let active = shelf.selectedGroupIndex == idx
    let focused = shelf.focusedRegion == .seasons && shelf.selectedGroupIndex == idx
    let textColor: Color = focused ? .black : .white.opacity(active ? 1 : 0.65)
    let fillColor: Color = focused ? .white : .white.opacity(active ? 0.20 : 0.08)
    return Button {
      shelf.focusedRegion = .seasons
      shelf.selectGroup(idx)
    } label: {
      Text(group.title)
        .font(.system(size: 14, weight: .semibold))
        .foregroundStyle(textColor)
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(fillColor, in: Capsule())
    }
    .buttonStyle(.plain)
  }

  private func episodeRow(idx: Int, ep: MediaItem) -> some View {
    let selected = shelf.focusedRegion == .episodes && shelf.focusedEpisodeIndex == idx
    let playing = isCurrent(ep)
    let bgOpacity: Double = selected ? 0.22 : (playing ? 0.11 : 0.05)
    let strokeOpacity: Double = selected ? 0.92 : 0
    return Button {
      shelf.focusedRegion = .episodes
      shelf.focusedEpisodeIndex = idx
      model.selectInPlayerEpisode(ep)
    } label: {
      VStack(alignment: .leading, spacing: 6) {
        VStack(alignment: .leading, spacing: 5) {
          HStack(spacing: 8) {
            Text(primaryLine(ep, index: idx))
              .font(.system(size: 16, weight: (selected || playing) ? .bold : .semibold))
              .foregroundStyle(playing ? Color.cyan : Color.white)
              .lineLimit(1)
            Spacer(minLength: 4)
            if playing {
              Image(systemName: "waveform")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(Color.cyan)
            }
          }
          MarqueeText(
            text: secondaryFilename(ep),
            font: .system(size: 13, weight: .regular),
            active: selected
          )
          .foregroundStyle(.white.opacity(selected ? 0.85 : 0.58))
          .frame(height: 18)
        }
        if let ratio = progressRatio(ep) {
          episodeProgressBar(ratio: ratio)
        }
      }
      .padding(.horizontal, 14)
      .padding(.vertical, 11)
      .background(
        Color.white.opacity(bgOpacity),
        in: RoundedRectangle(cornerRadius: 13, style: .continuous)
      )
      .overlay(
        RoundedRectangle(cornerRadius: 13, style: .continuous)
          .strokeBorder(Color.white.opacity(strokeOpacity), lineWidth: 2)
      )
    }
    .buttonStyle(.plain)
    .id(ep.id)
  }

  private func episodeProgressBar(ratio: CGFloat) -> some View {
    GeometryReader { bar in
      ZStack(alignment: .leading) {
        Capsule().fill(.white.opacity(0.14))
        Capsule().fill(.white.opacity(0.88)).frame(width: bar.size.width * ratio)
      }
    }
    .frame(height: 2.5)
  }

  private var episodesList: some View {
    ScrollViewReader { proxy in
      ScrollView(.vertical, showsIndicators: false) {
        LazyVStack(spacing: 8) {
          ForEach(Array(shelf.currentEpisodes.enumerated()), id: \.element.id) { idx, ep in
            episodeRow(idx: idx, ep: ep)
          }
        }
        .padding(.vertical, 2)
      }
      .onAppear {
        if shelf.currentEpisodes.indices.contains(shelf.focusedEpisodeIndex) {
          proxy.scrollTo(shelf.currentEpisodes[shelf.focusedEpisodeIndex].id, anchor: .center)
        }
      }
      .onChange(of: shelf.focusedEpisodeIndex) { _, idx in
        if shelf.currentEpisodes.indices.contains(idx) {
          withAnimation(.easeInOut(duration: 0.15)) {
            proxy.scrollTo(shelf.currentEpisodes[idx].id, anchor: .center)
          }
        }
      }
    }
  }



  var body: some View {
    ZStack(alignment: .trailing) {
      // Soft right-edge gradient scrim only — left video stays 100% unobstructed
      backdropScrim
      VStack(alignment: .leading, spacing: 14) {
        drawerHeader
        seasonTabs
        episodesList
      }
      .padding(22)
      .frame(width: 420)
      .frame(maxHeight: .infinity)
      .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
      .background(Color.black.opacity(0.52), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: 24, style: .continuous)
          .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
      )
      .padding(.vertical, 24)
      .padding(.trailing, 24)
    }
    .foregroundStyle(.white)
    .transition(.move(edge: .trailing).combined(with: .opacity))
  }
}
