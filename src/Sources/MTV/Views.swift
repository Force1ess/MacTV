import AVKit
import AppKit
import MTVCore
import SwiftUI

private let ink = TVPalette.background
private let accent = Color.primary.opacity(0.86)

@MainActor struct Artwork: View {
  @ObservedObject private var refresh: ArtworkRefresh
  let primaryAddresses: [String]
  let fallbackAddress: String?
  let fallbackBlur: CGFloat
  let placeholder: String
  var videoURL: URL? = nil
  var fitContent: Bool = false
  @State private var loadedImage: NSImage?
  @State private var loadedFromFallback = false
  init(address: String?, fallbackAddress: String? = nil, fallbackBlur: CGFloat = 0, refresh: ArtworkRefresh? = nil, placeholder: String = "film", videoURL: URL? = nil, fitContent: Bool = false) {
    self.init(primaryAddresses: address.map { [$0] } ?? [], fallbackAddress: fallbackAddress, fallbackBlur: fallbackBlur, refresh: refresh, placeholder: placeholder)
    self.videoURL = videoURL
    self.fitContent = fitContent
  }
  init(primaryAddresses: [String], fallbackAddress: String? = nil, fallbackBlur: CGFloat = 0, refresh: ArtworkRefresh? = nil, placeholder: String = "film") {
    self.primaryAddresses = primaryAddresses; self.fallbackAddress = fallbackAddress; self.fallbackBlur = fallbackBlur; self.placeholder = placeholder
    _refresh = ObservedObject(wrappedValue: refresh ?? .shared)
  }
  private struct Request: Hashable { let url: URL; let revision: UInt64; let access: ArtworkFileAccess; let isFallback: Bool }
  private var requests: [Request] {
    var seen = Set<URL>()
    let values = primaryAddresses.map { ($0, false) } + (fallbackAddress.map { [($0, true)] } ?? [])
    return values.compactMap { value, fallback in
      guard let url = URL(string: value), seen.insert(url).inserted else { return nil }
      return Request(url: url, revision: refresh.version(for: url), access: refresh.access(for: url), isFallback: fallback)
    }
  }
  private var videoRequest: VideoThumbnail.Request? {
    guard let videoURL, videoURL.isFileURL else { return nil }
    return .init(url: videoURL, access: refresh.access(for: videoURL), revision: refresh.version(for: videoURL))
  }
  private struct ArtworkTask: Hashable { let images: [Request]; let video: VideoThumbnail.Request? }
  var body: some View {
    GeometryReader { proxy in
      ZStack {
        Color(white: 0.095)
        if let loadedImage {
          if fitContent {
            Image(nsImage: loadedImage).resizable().scaledToFit()
              .padding(16)
              .blur(radius: loadedFromFallback ? fallbackBlur : 0)
          } else {
            Image(nsImage: loadedImage).resizable().scaledToFill()
              .blur(radius: loadedFromFallback ? fallbackBlur : 0)
          }
        } else {
          Image(systemName: placeholder).font(.system(size: 40)).foregroundStyle(.white.opacity(0.2))
        }
      }.frame(width: proxy.size.width, height: proxy.size.height).clipped()
    }.task(id: ArtworkTask(images: requests, video: videoRequest)) {
      loadedImage = nil
      loadedFromFallback = false
      let candidates = requests, video = videoRequest
      let primaryCandidates = candidates.filter { !$0.isFallback }
      let fallbackCandidates = candidates.filter { $0.isFallback }
      for candidate in primaryCandidates {
        // An unavailable image may use the declared fallback. A denied primary
        // must not use another address to evade withdrawal of its share access.
        guard candidate.access != .denied else { return }
        let image = await ArtworkCache.shared.image(for: candidate.url, revision: candidate.revision, access: candidate.access)
        guard !Task.isCancelled, requests == candidates else { return }
        if let image { loadedFromFallback = false; loadedImage = image; return }
      }
      if let video, let image = await VideoThumbnail.image(for: video),
        !Task.isCancelled, requests == candidates, videoRequest == video {
        loadedImage = image
        return
      }
      for candidate in fallbackCandidates {
        guard candidate.access != .denied else { return }
        let image = await ArtworkCache.shared.image(for: candidate.url, revision: candidate.revision, access: candidate.access)
        guard !Task.isCancelled, requests == candidates else { return }
        if let image { loadedFromFallback = true; loadedImage = image; return }
      }
    }
  }
}

/// Aspect-aware home hero backdrop:
/// - Widescreen backdrops (16:9 fanart/backdrop) fill edge-to-edge without distortion.
/// - Portrait posters (2:3 movie/series covers) render as a rich blurred ambient background
///   paired with a crisp, un-cropped 2:3 showcase poster on the right.
@MainActor struct HomeHeroBackdrop: View {
  let item: MediaItem
  @ObservedObject private var refresh = ArtworkRefresh.shared
  @State private var loadedImage: NSImage?

  private var candidateURLs: [URL] {
    var urls: [URL] = []
    var seen = Set<URL>()
    func add(_ url: URL?) {
      guard let url, seen.insert(url).inserted else { return }
      urls.append(url)
    }
    let posterRaw = item.poster ?? item.localMetadata?.seriesPoster
    if let posterRaw, let posterURL = URL(string: posterRaw) {
      if posterURL.isFileURL {
        for backdrop in LocalArtworkCandidates.backdrops(in: posterURL.deletingLastPathComponent()) {
          add(backdrop)
        }
      }
      add(posterURL)
    }
    if let fileRaw = item.url, let fileURL = URL(string: fileRaw), fileURL.isFileURL {
      for backdrop in LocalArtworkCandidates.backdrops(in: fileURL.deletingLastPathComponent()) {
        add(backdrop)
      }
    }
    return urls
  }

  private var isLandscape: Bool {
    guard let img = loadedImage, img.size.height > 0 else { return true }
    return (img.size.width / img.size.height) >= 1.2
  }

  var body: some View {
    GeometryReader { proxy in
      ZStack {
        Color(white: 0.08)
        if let img = loadedImage {
          if isLandscape {
            Image(nsImage: img)
              .resizable()
              .scaledToFill()
              .frame(width: proxy.size.width, height: proxy.size.height, alignment: .center)
              .clipped()
          } else {
            // Portrait poster: rich ambient wash + full-height (flush top-to-bottom) 2:3 showcase poster on the right.
            Image(nsImage: img)
              .resizable()
              .scaledToFill()
              .frame(width: proxy.size.width, height: proxy.size.height)
              .blur(radius: 56)
              .scaleEffect(1.18)
              .opacity(0.48)
              .clipped()
            HStack(spacing: 0) {
              Spacer(minLength: 0)
              let posterHeight = proxy.size.height
              let posterWidth = posterHeight * 2.0 / 3.0
              Image(nsImage: img)
                .resizable()
                .scaledToFill()
                .frame(width: posterWidth, height: posterHeight)
                .clipped()
                .overlay(
                  LinearGradient(
                    stops: [
                      .init(color: .black.opacity(0.32), location: 0),
                      .init(color: .clear, location: 0.14),
                      .init(color: .clear, location: 0.86),
                      .init(color: .black.opacity(0.32), location: 1),
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                  )
                )
                .shadow(color: .black.opacity(0.55), radius: 28, x: -10, y: 0)
                .padding(.trailing, 64)
            }
          }
        }
      }
      .frame(width: proxy.size.width, height: proxy.size.height)
      .clipped()
    }
    .task(id: item.id + "|" + (item.poster ?? "")) {
      loadedImage = nil
      for url in candidateURLs {
        let access = refresh.access(for: url)
        guard access != .denied else { return }
        let rev = refresh.version(for: url)
        if let image = await ArtworkCache.shared.image(for: url, revision: rev, access: access) {
          guard !Task.isCancelled else { return }
          loadedImage = image
          return
        }
      }
    }
  }
}

struct FolderSilhouetteShape: InsettableShape {
  var insetAmount: CGFloat = 0

  func inset(by amount: CGFloat) -> FolderSilhouetteShape {
    var copy = self
    copy.insetAmount += amount
    return copy
  }

  func path(in rect: CGRect) -> Path {
    let r = rect.insetBy(dx: insetAmount, dy: insetAmount)
    guard r.width > 16, r.height > 16 else { return Path(r) }
    let corner = min(16, r.height * 0.115)
    let tabHeight = r.height * 0.135
    let tabEndX = r.minX + r.width * 0.36
    let slopeEndX = r.minX + r.width * 0.47

    var path = Path()
    path.move(to: CGPoint(x: r.minX + corner, y: r.minY))
    path.addLine(to: CGPoint(x: tabEndX - corner * 0.4, y: r.minY))
    path.addCurve(
      to: CGPoint(x: slopeEndX, y: r.minY + tabHeight),
      control1: CGPoint(x: tabEndX + corner * 0.5, y: r.minY),
      control2: CGPoint(x: slopeEndX - corner * 0.85, y: r.minY + tabHeight)
    )
    path.addLine(to: CGPoint(x: r.maxX - corner, y: r.minY + tabHeight))
    path.addArc(
      center: CGPoint(x: r.maxX - corner, y: r.minY + tabHeight + corner),
      radius: corner, startAngle: .degrees(-90), endAngle: .degrees(0), clockwise: false)
    path.addLine(to: CGPoint(x: r.maxX, y: r.maxY - corner))
    path.addArc(
      center: CGPoint(x: r.maxX - corner, y: r.maxY - corner),
      radius: corner, startAngle: .degrees(0), endAngle: .degrees(90), clockwise: false)
    path.addLine(to: CGPoint(x: r.minX + corner, y: r.maxY))
    path.addArc(
      center: CGPoint(x: r.minX + corner, y: r.maxY - corner),
      radius: corner, startAngle: .degrees(90), endAngle: .degrees(180), clockwise: false)
    path.addLine(to: CGPoint(x: r.minX, y: r.minY + corner))
    path.addArc(
      center: CGPoint(x: r.minX + corner, y: r.minY + corner),
      radius: corner, startAngle: .degrees(180), endAngle: .degrees(270), clockwise: false)
    path.closeSubpath()
    return path
  }
}


struct MarqueeText: View {
  let text: String
  let font: Font
  let active: Bool
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var textWidth: CGFloat = 0
  @State private var containerWidth: CGFloat = 0
  @State private var offsetX: CGFloat = 0

  private var overflow: CGFloat { max(0, textWidth - containerWidth) }

  var body: some View {
    GeometryReader { proxy in
      let width = proxy.size.width
      ZStack(alignment: .leading) {
        if active && overflow > 2 && !reduceMotion {
          Text(text)
            .font(font)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .offset(x: offsetX)
        } else {
          Text(text)
            .font(font)
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(width: width, alignment: .leading)
        }
      }
      .frame(width: width, alignment: .leading)
      .clipped()
      .background(
        Text(text)
          .font(font)
          .lineLimit(1)
          .fixedSize(horizontal: true, vertical: false)
          .hidden()
          .background(
            GeometryReader { textGeo in
              Color.clear.onAppear { textWidth = textGeo.size.width }
                .onChange(of: text) { _, _ in textWidth = textGeo.size.width }
            }
          )
      )
      .onAppear { containerWidth = width }
      .onChange(of: width) { _, newValue in containerWidth = newValue }
    }
    .frame(height: 22)
    .task(id: "\(active)|\(text)|\(Int(overflow))") {
      offsetX = 0
      guard active, overflow > 2, !reduceMotion else { return }
      let travel = overflow + 14
      let duration = max(1.6, Double(travel) / 42.0)
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(1))
        guard !Task.isCancelled else { break }
        withAnimation(.linear(duration: duration)) {
          offsetX = -travel
        }
        try? await Task.sleep(for: .seconds(duration + 1.2))
        guard !Task.isCancelled else { break }
        withAnimation(.easeOut(duration: 0.35)) {
          offsetX = 0
        }
      }
    }
  }
}

struct TVFolderGlyph: View {
  let selected: Bool
  var width: CGFloat = 46

  var body: some View {
    let folderW = width
    let folderH = folderW / 1.26
    let tabHeight = folderH * 0.145
    let frontTop = tabHeight + folderH * 0.06
    let corner = min(7, folderH * 0.16)

    ZStack(alignment: .bottom) {
      FolderSilhouetteShape()
        .fill(
          LinearGradient(
            colors: [
              Color(red: 0.35, green: 0.54, blue: 0.80),
              Color(red: 0.22, green: 0.36, blue: 0.56)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
          )
        )
      RoundedRectangle(cornerRadius: corner, style: .continuous)
        .fill(
          LinearGradient(
            colors: [
              Color(red: 0.48, green: 0.72, blue: 0.98),
              Color(red: 0.28, green: 0.48, blue: 0.76)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
          )
        )
        .overlay(
          RoundedRectangle(cornerRadius: corner, style: .continuous)
            .strokeBorder(Color.white.opacity(selected ? 0.48 : 0.26), lineWidth: 0.8)
        )
        .frame(height: max(0, folderH - frontTop))
    }
    .frame(width: folderW, height: folderH)
    .clipShape(FolderSilhouetteShape())
    .shadow(color: .black.opacity(0.32), radius: 5, y: 2)
  }
}

struct TVFolderTile: View {
  let title: String
  let selected: Bool
  var pinned: Bool = false

  var body: some View {
    HStack(spacing: 16) {
      TVFolderGlyph(selected: selected, width: 46)
      Text(title)
        .font(.system(size: 16, weight: .semibold))
        .foregroundStyle(.primary)
        .lineLimit(2)
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
      if pinned {
        Image(systemName: "pin.fill")
          .font(.system(size: 12, weight: .semibold))
          .foregroundStyle(Color(red: 0.48, green: 0.72, blue: 0.98).opacity(selected ? 0.95 : 0.75))
      }
      Image(systemName: "chevron.right")
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(.white.opacity(selected ? 0.72 : 0.26))
    }
    .padding(.horizontal, 18)
    .frame(height: 76)
    .background(
      RoundedRectangle(cornerRadius: 16, style: .continuous)
        .fill(
          LinearGradient(
            colors: [
              Color.white.opacity(selected ? 0.13 : 0.075),
              Color.white.opacity(selected ? 0.075 : 0.04)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
          )
        )
    )
    .overlay(
      RoundedRectangle(cornerRadius: 16, style: .continuous)
        .strokeBorder(
          Color.white.opacity(selected ? 0.92 : 0.10),
          lineWidth: selected ? 2.5 : 1
        )
    )
    .shadow(color: .white.opacity(selected ? 0.16 : 0), radius: 12)
    .shadow(color: .black.opacity(selected ? 0.45 : 0.20), radius: selected ? 16 : 8, y: selected ? 8 : 4)
  }
}

struct TVButton<Content: View>: View {
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(\.tvGlassEnabled) private var glassEnabled
  let selected: Bool
  var showsFocusRing = true
  var subtleFocus = false
  let action: () -> Void
  let hover: () -> Void
  @ViewBuilder let content: () -> Content
  @ViewBuilder private var focusBackground: some View {
    let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
    if selected && showsFocusRing {
      if subtleFocus {
        shape.fill(Color.primary.opacity(contrast == .increased ? 0.28 : 0.14))
      } else {
        ZStack {
          shape.fill(
            LinearGradient(
              colors: [
                Color.primary.opacity(contrast == .increased ? 0.34 : 0.24),
                Color.primary.opacity(contrast == .increased ? 0.22 : 0.14),
              ],
              startPoint: .top, endPoint: .bottom
            )
          )
          if !reduceTransparency && glassEnabled {
            if #available(macOS 26, *) {
              shape.fill(.clear).glassEffect(.regular, in: shape)
            }
          }
        }
      }
    } else {
      Color.clear
    }
  }
  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
    Button(action: action) { content().contentShape(Rectangle()) }
      .buttonStyle(.plain).focusable(false)
      .background(focusBackground)
      .overlay(
        shape.strokeBorder(
          LinearGradient(
            colors: [
              Color.primary.opacity(selected && showsFocusRing ? 0.90 : 0),
              Color.primary.opacity(selected && showsFocusRing ? 0.52 : 0),
            ],
            startPoint: .top, endPoint: .bottom
          ),
          lineWidth: subtleFocus ? 2.5 : 2
        )
      )
      .brightness(selected && showsFocusRing && subtleFocus ? 0.05 : 0)
      .scaleEffect(selected && showsFocusRing && !reduceMotion ? (subtleFocus ? 1.03 : 1.025) : 1)
      .shadow(color: Color.primary.opacity(selected && showsFocusRing ? 0.14 : 0), radius: 12)
      .shadow(color: .black.opacity(selected && showsFocusRing ? 0.30 : 0), radius: 14, y: 6)
      .animation(
        reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.82), value: selected
      )
      .tvPointerFocus { hover() }
  }
}

struct RootView: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.colorScheme) private var systemColorScheme
  @ObservedObject var model: AppModel
  var body: some View {
    GeometryReader { geometry in
      let scale = max(1, min(geometry.size.width / 1280, geometry.size.height / 720))
      let canvas = CGSize(width: geometry.size.width / scale, height: geometry.size.height / scale)
      ZStack(alignment: .top) {
        ink.ignoresSafeArea()
        VStack(spacing: 0) {
          navigation.padding(.horizontal, 64).padding(.top, 16).padding(.bottom, 12)
            .background(ink)
          if let error = model.sourceError, model.section != .settings {
            Label(error, systemImage: "exclamationmark.circle")
              .font(.system(size: 16, weight: .medium)).foregroundStyle(.orange).lineLimit(2)
              .frame(maxWidth: .infinity, alignment: .leading)
              .padding(.horizontal, 64).padding(.bottom, 14).background(ink)
          }
          if model.libraryNeedsAttention && (model.section == .home || model.section == .library) {
            Label(model.libraryStatus, systemImage: "externaldrive.badge.exclamationmark")
              .font(.system(size: 16, weight: .medium)).foregroundStyle(.secondary)
              .frame(maxWidth: .infinity, alignment: .leading)
              .padding(.horizontal, 64).padding(.bottom, 14).background(ink)
          }
          ScrollViewReader { scroll in
            ScrollView {
              VStack(alignment: .leading, spacing: model.section == .home ? 34 : 20) {
                if model.section == .home {
                  hero.foregroundStyle(.white).frame(height: max(380, min(540, canvas.height * 0.52)))
                    .padding(.horizontal, -64)
                  appRow
                  if !model.continueWatching.entries.isEmpty { ContinueWatchingRow(model: model) }
                  if !model.watchlist.entries.isEmpty { SavedContentShelf(model: model, shelf: .watchlist) }
                  if let error = model.watchlist.error {
                    Label(L("待看片单暂不可用：") + error, systemImage: "exclamationmark.circle")
                      .font(.system(size: 16)).foregroundStyle(.secondary)
                  }
                  if let error = model.continueWatching.error {
                    Label(L("继续观看暂不可用：") + error, systemImage: "exclamationmark.circle")
                      .font(.system(size: 16)).foregroundStyle(.secondary)
                  }
                } else if model.hasContextSidebar {
                  ContextSidebarHintBar(model: model).padding(.top, 4)
                } else if !(model.moduleIsStreamlined && model.modulePath.isEmpty && !model.hasBilibiliTabs) {
                  sectionHeading.padding(.top, model.section == .settings ? 6 : 8)
                }
                if model.section == .home || model.section == .library || model.section == .bilibili
                {
                  mediaGrid(width: canvas.width)
                    .id("\(model.section.rawValue)-\(model.activePlugin?.id ?? "")")
                } else if model.section == .extensions {
                  extensions
                } else {
                  settings
                }
              }.padding(.horizontal, 64).padding(.top, model.section == .home ? 0 : 8).padding(.bottom, 70).id("top")
            }
            .focusEffectDisabled()
            .overlayPreferenceValue(MediaTitleAnchorKey.self) { anchors in
              MediaFocusObserver(model: model, anchors: anchors).allowsHitTesting(false)
            }
            .onChange(of: canvas) { _, _ in
              scrollContent(using: scroll, animated: false)
            }
            .onChange(of: model.focus.row) { _, _ in
              scrollContent(using: scroll, animated: true)
            }
            .onChange(of: model.focus.column) { _, _ in
              if model.section == .settings {
                scrollContent(using: scroll, animated: true)
              }
            }
            .onChange(of: model.settingsSidebarFocus) { _, _ in
              if model.section == .settings {
                scrollContent(using: scroll, animated: true)
              }
            }
            .onChange(of: model.section) { _, _ in
              scrollContent(using: scroll, animated: false)
            }
          }
        }
        if model.contextSidebarVisible { LeftContextSidebar(model: model) }
        if model.loading {
          HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text(L("正在加载")).font(.system(size: 14))
          }
          .padding(16).background(.ultraThinMaterial, in: Capsule()).frame(
            maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing
          ).padding(30)
        }
        if let detail = model.detail, !model.playbackPresented {
          DetailView(model: model, item: detail).foregroundStyle(.white).preferredColorScheme(.dark)
        }
        if model.playbackPresented, model.mpvEngine == nil { PlayerScreen(model: model).foregroundStyle(.white).environment(\.colorScheme, .dark).preferredColorScheme(.dark) }
        if model.playbackQualityVisible { PlaybackQualityPanel(model: model) }
        if model.playbackEpisodesVisible { PlayerEpisodesPanel(model: model).preferredColorScheme(.dark) }
        if model.playbackSpeedVisible { PlaybackSpeedPanel(model: model).preferredColorScheme(.dark) }
        if model.playbackVolumeVisible { PlaybackVolumePanel(model: model).preferredColorScheme(.dark) }
        if model.appearanceVisible { TVAppearancePanel(model: model) }
        if model.preparingPlayback || model.loadingNextVideo {
          ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 16) {
              ProgressView().controlSize(.large)
              Text(L("正在加载")).font(.system(size: 17)).foregroundStyle(.secondary)
            }
            .environment(\.colorScheme, .dark)
          }
        }
        if model.information.isPresented { AboutMacTVPanel(controller: model.information) }
        if model.setupGuideVisible { SetupGuide(model:model) }
        if model.sourceSetup.isPresented { SourceSetupPanel(controller: model.sourceSetup, error: model.sourceError) }
        if model.savedSources.isPresented { SavedSourcesPanel(controller: model.savedSources) }
        if model.libraryOverview.isPresented { LibraryOverviewPanel(controller: model.libraryOverview,
          refresh: { model.presentLibraryOverview() }, search: { model.showOverviewKeyboard() }, clear: { model.searchLibraryOverview("") }) }
        if model.smb.isPresented { SMBPanel(controller: model.smb) }
        if model.localFolders.isPresented { LocalFolderPanel(controller: model.localFolders) }
        if model.navigationCustomizationVisible { TVNavigationPanel(model: model) }
        if model.pluginManager.isPresented { PluginManagerPanel(controller: model.pluginManager) }
        if model.pluginFolders.isPresented { LocalFolderPanel(controller: model.pluginFolders) }
        if model.romFolders.isPresented { LocalFolderPanel(controller: model.romFolders) }
        if model.metadata.isPresented { MetadataPanel(controller: model.metadata) }
        if model.automaticMetadata.isPresented {
          AutomaticMetadataPanel(controller: model.automaticMetadata)
        }
        if model.phoneCompanion.isPanelPresented { PhoneCompanionPanel(model: model, service: model.phoneCompanion) }
        if model.bluetooth.isPresented { BluetoothPanel(controller: model.bluetooth) }
        if model.wifi.isPresented { WiFiPanel(controller: model.wifi) }
        if model.deepSeekHarness.isOverlayPresented && !model.keyboardVisible { DeepSeekAssistantOverlay(model: model, harness: model.deepSeekHarness) }
        if model.deepSeekHarness.isSettingsPresented && !model.keyboardVisible { DeepSeekAssistantSettingsPanel(model: model, harness: model.deepSeekHarness) }
        if model.keyboardVisible { KeyboardScreen(model: model) }
        if model.accountSettingsVisible && !model.login.isPresented { TVAccounts(model: model) }
        if model.login.isPresented { LoginPanel(controller: model.login) }
        if model.mediaSessionConsent != nil { MediaSessionConsentPanel(model: model) }
        if model.enginePickerVisible { PlaybackEnginePicker(model: model) }
        if model.audioOutputVisible { AudioOutputPanel(model: model) }
        if model.libraryBrowser.isPresented { LibraryBrowsePanel(controller: model.libraryBrowser) }
        if model.videoPresentation.isPresented { VideoPresentationPanel(controller: model.videoPresentation) }
        if model.playbackTracks.isPresented { PlaybackTracksPanel(controller: model.playbackTracks) }
        if model.episodeChoices != nil { EpisodeContinuationPanel(model: model) }
        if model.checkingModuleContinuation {
          ZStack {
            TVPopupBackdrop()
            VStack(spacing: 28) {
              ProgressView("正在核对" + model.checkingContinuationLabel + "…")
              TVButton(selected: true, action: { model.cancelCheckingModuleContinuation() }, hover: {}) {
                Text(L("返回播放")).font(.system(size: 20, weight: .semibold)).frame(width: 220, height: 64)
              }
            }.padding(40).frame(width: 520).tvPopupSurface()
          }
        }
        if model.itemActions.isPresented { ItemActionPanel(controller: model.itemActions) }
        if model.continueWatching.menuID != nil { ContinueWatchingMenu(controller: model.continueWatching) }
        if model.watchlist.menuID != nil { WatchlistMenu(controller: model.watchlist) }
        if model.continueWatching.recoveryPresented { ContinueWatchingRecoveryPanel(controller: model.continueWatching) }
        if let toast = model.toastMessage { toastOverlay(toast) }
        if let notice = model.notice { noticeOverlay(notice) }
        if model.nativeMedia.isPresented { NativeMediaPanel(controller:model.nativeMedia) }
      }
      .foregroundStyle(.primary)
      .onAppear { model.applySystemAppearance() }
      .onChange(of: model.appearance) { _, _ in model.applySystemAppearance() }
        .environment(\.colorScheme, model.appearance.scheme ?? systemColorScheme)
        .environment(\.tvGlassEnabled, model.glassEnabled)
        .frame(width: canvas.width, height: canvas.height)
        .scaleEffect(scale, anchor: .topLeading)
    }.frame(minWidth: 1100, minHeight: 700)
  }
  var navigation: some View {
    HStack(spacing: 0) {
      HStack(spacing: 8) {
        Text(AppBrand.name).font(.system(size: 30, weight: .bold, design: .rounded)).tracking(-1.5)
      }.frame(width: 150, alignment: .leading)
      Spacer()
      HStack(spacing: 3) {
        ForEach(Array(model.visibleNavigationTabs.enumerated()), id: \.offset) { index, section in
          let focused = model.focus.row == 0 && model.focus.column == index
          Button {
            model.focusNavigation(at: index)
          } label: {
            Text(section.title).font(.system(size: 17, weight: .semibold))
              .foregroundStyle(
                focused ? Color(nsColor: .textBackgroundColor) : Color.primary.opacity(model.activeNavigationTab == section ? 1 : 0.66)
              )
              .padding(.horizontal, 23).padding(.vertical, 13)
              .background(
                focused ? Color.primary : Color.primary.opacity(model.activeNavigationTab == section ? 0.12 : 0),
                in: Capsule())
          }.buttonStyle(.plain).focusable(false).tvPointerFocus { model.focusNavigation(at: index) }
        }
      }.padding(6).tvGlass(radius: 40)
        
        .shadow(color: .black.opacity(0.2), radius: 20, y: 8)
      Spacer()
      HStack(spacing: 14) {
        Button {
          model.deepSeekHarness.openOverlay()
        } label: {
          Image(systemName: "sparkles")
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(model.deepSeekHarness.runtimeState == "running" ? Color.cyan : Color.primary.opacity(0.75))
            .frame(width: 36, height: 36)
            .background(.primary.opacity(0.10), in: Circle())
        }
        .buttonStyle(.plain).focusable(false)
        Text(Date(), style: .time).font(.system(size: 19, weight: .medium)).monospacedDigit().foregroundStyle(.secondary)
      }.frame(width: 150, alignment: .trailing)
    }.id("row-0")
  }
  var hero: some View {
    let ink = Color.black
    let current = model.selectedHero
    let carouselItems = model.heroItems
    let activeDot = carouselItems.firstIndex(where: { $0.id == current?.id }) ?? (carouselItems.isEmpty ? 0 : model.heroIndex % carouselItems.count)
    return ZStack(alignment: .leading) {
      if let current {
        HomeHeroBackdrop(item: current)
          .id(current.id)
          .transition(.opacity)
      } else {
        Color(white: 0.08)
      }
      LinearGradient(
        stops: [
          .init(color: .black.opacity(0.76), location: 0),
          .init(color: .black.opacity(0.28), location: 0.52),
          .init(color: .clear, location: 1),
        ], startPoint: .leading, endPoint: .trailing)
      LinearGradient(
        stops: [
          .init(color: .black.opacity(0.32), location: 0),
          .init(color: .clear, location: 0.35),
          .init(color: ink.opacity(0.22), location: 0.68),
          .init(color: ink, location: 1),
        ], startPoint: .top, endPoint: .bottom)
      VStack(alignment: .leading, spacing: 18) {
        Spacer(minLength: 0)
        if let subtitle = current?.subtitle, !subtitle.isEmpty {
          Text(subtitle)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.white.opacity(0.76))
            .padding(.horizontal, 12).padding(.vertical, 5)
            .background(.white.opacity(0.14), in: Capsule())
        }
        Text(current?.title ?? L("MacTV"))
          .font(.system(size: 50, weight: .bold)).tracking(-1.5).lineSpacing(2).lineLimit(2)
          .shadow(color: .black.opacity(0.45), radius: 16, y: 4)
        Text(current?.overview.isEmpty == false ? (current?.overview ?? "") : L("添加本地文件夹或 NAS 开始观影"))
          .font(.system(size: 16, weight: .medium)).foregroundStyle(.white.opacity(0.82))
          .lineSpacing(4).lineLimit(2).fixedSize(horizontal: false, vertical: true).frame(maxWidth: 580, alignment: .leading)
        HStack(spacing: 14) {
          Button {
            if let item = current { model.activateCard(item) }
            else if model.needsSMBReconnect { model.reconnectSMB() }
            else { model.presentSourceSetup() }
          } label: {
            Label(
              LT(current == nil ? (model.needsSMBReconnect ? "连接 NAS" : "添加来源") : (current?.isLibraryCollection == true ? "浏览剧集" : "播放")),
              systemImage: "play.fill"
            ).font(.system(size: 17, weight: .semibold))
              .foregroundStyle(.black).padding(.horizontal, 28).padding(.vertical, 14).background(
                .white, in: Capsule())
          }.buttonStyle(.plain).focusable(false)
            .scaleEffect(model.focus.row == 1 && !reduceMotion ? 1.05 : 1)
            .shadow(color: .white.opacity(model.focus.row == 1 ? 0.28 : 0), radius: 18)
            .tvPointerFocus { model.focus.select(row: 1, column: 0) }
        }.padding(.top, 2)
      }.padding(.leading, 64).padding(.bottom, 34).frame(
        maxWidth: 740, maxHeight: .infinity, alignment: .bottomLeading)
      .animation(reduceMotion ? nil : .easeInOut(duration: 0.45), value: current?.id)

      if carouselItems.count > 1 {
        HStack(spacing: 8) {
          Button { model.stepHero(-1) } label: {
            Image(systemName: "chevron.left")
              .font(.system(size: 12, weight: .bold))
              .foregroundStyle(.white.opacity(0.7))
              .frame(width: 26, height: 26)
              .background(.white.opacity(0.12), in: Circle())
          }.buttonStyle(.plain).focusable(false)
          ForEach(Array(carouselItems.enumerated()), id: \.element.id) { idx, _ in
            let active = idx == activeDot
            Button { model.selectHero(at: idx) } label: {
              Capsule()
                .fill(Color.white.opacity(active ? 0.95 : 0.34))
                .frame(width: active ? 24 : 7, height: 6)
                .animation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.8), value: activeDot)
            }.buttonStyle(.plain).focusable(false)
          }
          Button { model.stepHero(1) } label: {
            Image(systemName: "chevron.right")
              .font(.system(size: 12, weight: .bold))
              .foregroundStyle(.white.opacity(0.7))
              .frame(width: 26, height: 26)
              .background(.white.opacity(0.12), in: Circle())
          }.buttonStyle(.plain).focusable(false)
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(.black.opacity(0.32), in: Capsule())
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .padding(.bottom, 14)
      }
    }
    .animation(reduceMotion ? nil : .easeInOut(duration: 0.55), value: current?.id)
    .clipped().id("row-1")
  }
  var appRow: some View {
    VStack(alignment: .leading, spacing: 18) {
      Text(L("你的应用")).font(.system(size: 24, weight: .bold)).tracking(-0.5)
      ScrollViewReader { shelf in
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(alignment: .top, spacing: 24) {
            appCard(
              0, title: L("影片库"), symbol: "play.rectangle.on.rectangle.fill",
              colors: [.blue, .indigo]
            ) { model.navigate(.library) }
            .id("home-module-0")
            ForEach(Array(model.homePlugins.enumerated()), id: \.element.id) { index, plugin in
              pluginCard(plugin, column: index + 1).id("home-module-\(index + 1)")
            }
            appCard(
              model.homePlugins.count + 1, title: L("搜索"),
              symbol: "magnifyingglass", colors: [.gray, .black]
            ) { model.showKeyboard() }
            .id("home-module-\(model.homePlugins.count + 1)")
          }.padding(.vertical, 8).padding(.horizontal, 6)
        }.padding(.horizontal, -6)
          .onChange(of: model.focus.column) { _, column in
            if model.focus.row == 2 {
              withAnimation(.easeInOut(duration: 0.2)) {
                shelf.scrollTo("home-module-\(column)", anchor: .center)
              }
            }
          }
          .onChange(of: model.focus.row) { _, row in
            if row == 2 { shelf.scrollTo("home-module-\(model.focus.column)", anchor: .center) }
          }
      }
    }.id("row-2")
  }
  func pluginCard(_ plugin: PluginRecord, column: Int) -> some View {
    let presentation = plugin.manifest.presentation
    let tint: Color =
      switch presentation?.tint {
      case "pink": .pink
      case "cyan": .cyan
      case "blue": .blue
      case "purple": .purple
      default: .indigo
      }
    return appCard(
      column, title: plugin.title,
      symbol: presentation?.symbol ?? "puzzlepiece.extension", colors: [tint, .black], brandIcon: BrandIcon.image(for: plugin), unavailable: !plugin.isAvailable
    ) { model.openModule(plugin) }
  }
  func appCard(
    _ column: Int, title: String, symbol: String, colors: [Color], brandIcon: NSImage? = nil, unavailable: Bool = false,
    action: @escaping () -> Void
  ) -> some View {
    let selected = model.focus.row == (model.section == .home ? 2 : 1) && model.focus.column == column
    return TVButton(
      selected: selected, showsFocusRing: false,
      action: action,
      hover: { model.focus.select(row: model.section == .home ? 2 : 1, column: column) }
    ) {
      VStack(spacing: 13) {
        ZStack {
          RoundedRectangle(cornerRadius: 22).fill(
            LinearGradient(
              colors: colors.map { $0.opacity(0.65) }, startPoint: .topLeading,
              endPoint: .bottomTrailing))
          RoundedRectangle(cornerRadius: 22).fill(
            LinearGradient(
              colors: [.white.opacity(0.15), .clear, .black.opacity(0.2)], startPoint: .top,
              endPoint: .bottom))
          if let icon = brandIcon {
            Image(nsImage: icon).resizable().interpolation(.high).scaledToFit().frame(width: 76, height: 76)
          } else {
            Image(systemName: symbol).font(.system(size: 34, weight: .medium))
          }
        }
        .frame(height: 124)
        .overlay(
          RoundedRectangle(cornerRadius: 22, style: .continuous)
            .strokeBorder(Color.white.opacity(selected ? 0.92 : 0), lineWidth: 3)
        )
        .brightness(selected ? 0.08 : 0)
        .scaleEffect(selected && !reduceMotion ? 1.045 : 1)
        .animation(reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.82), value: selected)
        .shadow(color: .white.opacity(selected ? 0.20 : 0), radius: 14)
        .shadow(color: .black.opacity(selected ? 0.55 : 0), radius: 20, y: 8)
        Text(title).font(.system(size: 16, weight: .semibold))
        if unavailable {
          Text(L("开发中")).font(.system(size: 11)).foregroundStyle(.secondary)
        }
      }.padding(5).padding(.bottom, 8).frame(maxWidth: .infinity, alignment: .top)
    }.frame(width: 220)
  }
  private var moduleUtilities: some View {
    HStack(spacing: 10) {
      if model.bilibiliToolbarHasPrimary {
        moduleUtility(model.modulePrimaryTitle,
          symbol: !model.modulePath.isEmpty ? "arrow.uturn.backward" : model.moduleSupportsSearch ? "magnifyingglass" : "arrow.clockwise", column: 0) {
          model.modulePrimaryAction()
        }
      }
      if model.isRetroArchModule {
        moduleUtility(L("刷新"), symbol: "arrow.clockwise", column: 1) {
          model.loadRetroArch(query: model.search)
        }
        moduleUtility(L("ROM 目录"), symbol: "folder.badge.plus", column: 2) {
          model.presentRetroArchROMFolderPicker()
        }
        moduleUtility(L("打开 RetroArch"), symbol: "arcade.stick.console", column: 3) {
          model.openRetroArchApp()
        }
      }
      if model.moduleSupportsLookup {
        moduleUtility(L("视频号"), symbol: "link", column: model.moduleLookupColumn) {
          model.showModuleLookup()
        }
      }
      if let plugin = model.activePlugin, plugin.manifest.authentication != nil {
        let status = model.login.accountErrors[plugin.id] != nil ? L("登录异常")
          : model.login.savedSessions.contains(plugin.id) ? L("已登录") : L("未登录")
        moduleUtility(status, symbol: "person.crop.circle", column: model.moduleAccountColumn) {
          model.showLogin(plugin)
        }
      }
    }.layoutPriority(1)
  }
  private func moduleUtility(_ title: String, symbol: String, column: Int, action: @escaping () -> Void) -> some View {
    TVButton(selected: model.focus.row == model.moduleToolbarRow && model.focus.column == column,
      action: action, hover: { model.focus.select(row: model.moduleToolbarRow, column: column) }) {
      Label(title, systemImage: symbol).font(.system(size: 16, weight: .medium))
        .lineLimit(1).fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
  }
  private func toolbarChip(_ title: String, symbol: String, selected: Bool, action: @escaping () -> Void, hover: @escaping () -> Void) -> some View {
    TVButton(selected: selected, action: action, hover: hover) {
      Label(title, systemImage: symbol)
        .font(.system(size: 17, weight: .medium))
        .lineLimit(1)
        .padding(.horizontal, 18).frame(height: 48)
        .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
  }
  var sectionHeading: some View {
    VStack(alignment: .leading, spacing: 14) {
      if model.moduleIsStreamlined {
        if !model.modulePath.isEmpty {
          Text(model.moduleLocationTitle)
            .font(.system(size: 20, weight: .semibold))
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
      } else if model.hasModuleSubnavigation {
        HStack(spacing: 14) {
          if !model.modulePath.isEmpty {
            Text(model.moduleLocationTitle).font(.system(size: 20, weight: .semibold)).foregroundStyle(.secondary).lineLimit(1)
          } else if let plugin = model.activePlugin, let icon = BrandIcon.image(for: plugin) {
            Image(nsImage: icon).resizable().scaledToFit().frame(width: 30, height: 30).clipShape(RoundedRectangle(cornerRadius: 8))
            Text(model.moduleTitle).font(.system(size: 22, weight: .bold))
            if model.isRetroArchModule {
              let coreSummary = model.retroArchSnapshot.cores.isEmpty
                ? (model.retroArchSnapshot.appURL == nil ? L("未安装") : L("待下载核心"))
                : model.retroArchSnapshot.cores.prefix(4).map(\.name).joined(separator: " · ")
              Text(coreSummary)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12).padding(.vertical, 5)
                .background(.primary.opacity(0.08), in: Capsule())
            }
          }
          Spacer(minLength: 16)
          moduleUtilities
        }
      } else if model.section == .library, !model.libraryPath.isEmpty {
        Text(([L("影片")] + model.libraryPath.map(\.title)).joined(separator: "  ›  "))
          .font(.system(size: 22, weight: .semibold)).foregroundStyle(.secondary).lineLimit(1)
      } else if model.section == .bilibili, !model.modulePath.isEmpty {
        Text(model.moduleLocationTitle).font(.system(size: 22, weight: .semibold)).foregroundStyle(.secondary).lineLimit(1)
      }
      if model.hasBilibiliTabs {
        BilibiliNavigation(model: model)
      } else if model.hasRetroArchSystemTabs {
        retroArchSystemBar
      }
      if model.section == .library || (model.section == .bilibili && !model.hasModuleSubnavigation && !model.moduleIsStreamlined) {
        HStack(spacing: 12) {
          TVButton(
            selected: model.focus.row == model.moduleToolbarRow && model.focus.column == 0,
            action: {
              if model.section == .bilibili {
                model.modulePrimaryAction()
              } else {
                if !model.hasLibrarySource { model.presentSourceSetup() } else { model.showKeyboard() }
              }
            },
            hover: { model.focus.select(row: model.moduleToolbarRow, column: 0) }
          ) {
            Label(
              model.section == .bilibili
                ? model.modulePrimaryTitle : (!model.hasLibrarySource ? L("添加来源") : (model.search.isEmpty ? L("搜索影片…") : model.search)),
              systemImage: model.section == .bilibili && !model.modulePath.isEmpty
                ? "arrow.uturn.backward"
                : (model.section == .bilibili && !model.moduleSupportsSearch
                  ? "arrow.clockwise" : "magnifyingglass")
            )
            .font(.system(size: 18, weight: .medium))
            .foregroundStyle(model.search.isEmpty && model.hasLibrarySource ? .secondary : .primary)
            .padding(.horizontal, 18).frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
          }
          if model.section == .bilibili, let plugin = model.activePlugin,
            plugin.manifest.authentication != nil
          {
            toolbarChip(model.login.accountTitle(for: plugin), symbol: "person.crop.circle",
              selected: model.focus.row == model.moduleToolbarRow && model.focus.column == 1,
              action: { model.showLogin(plugin) },
              hover: { model.focus.select(row: model.moduleToolbarRow, column: 1) })
          }
          if model.section == .library, !model.libraryPath.isEmpty {
            toolbarChip(L("返回"), symbol: "arrow.uturn.backward",
              selected: model.focus.row == 1 && model.focus.column == 1,
              action: { model.backLibraryCollection() },
              hover: { model.focus.select(row: 1, column: 1) })
            toolbarChip(L("匹配信息"), symbol: "wand.and.stars",
              selected: model.focus.row == 1 && model.focus.column == 2,
              action: { if let series = model.libraryPath.first { model.metadata.present(series) } },
              hover: { model.focus.select(row: 1, column: 2) })
          }
          if model.section == .bilibili, model.moduleSupportsLookup {
            toolbarChip(L("视频号"), symbol: "link",
              selected: model.focus.row == model.moduleToolbarRow && model.focus.column == model.moduleLookupColumn,
              action: { model.showModuleLookup() },
              hover: { model.focus.select(row: model.moduleToolbarRow, column: model.moduleLookupColumn) })
          }
          if model.section == .library && model.needsSMBReconnect {
            toolbarChip(L("连接 NAS"), symbol: "externaldrive.connected.to.line.below",
              selected: model.focus.row == 1 && model.focus.column == model.smbReconnectColumn,
              action: { model.reconnectSMB() },
              hover: { model.focus.select(row: 1, column: model.smbReconnectColumn) })
          }
          if model.section == .library && model.libraryPath.isEmpty {
            toolbarChip(L("来源"), symbol: "rectangle.stack",
              selected: model.focus.row == 1 && model.focus.column == model.savedSourcesColumn,
              action: { model.presentSavedSources() },
              hover: { model.focus.select(row: 1, column: model.savedSourcesColumn) })
            toolbarChip(model.libraryBrowseOptions.orderSummary, symbol: "arrow.up.arrow.down",
              selected: model.focus.row == 1 && model.focus.column == model.libraryBrowseColumn,
              action: { model.presentLibraryBrowse() },
              hover: { model.focus.select(row: 1, column: model.libraryBrowseColumn) })
          }
        }
      }
    }.id(model.section == .settings || model.section == .extensions || model.hasBilibiliTabs || !model.moduleHasToolbarRow ? "heading" : "row-\(model.moduleToolbarRow)")
  }
  func mediaGrid(width: CGFloat) -> some View {
    let cardWidth = max(
      130, (width - 128 - CGFloat(model.gridColumns - 1) * 24) / CGFloat(model.gridColumns))
    let landscape =
      (model.section == .bilibili && !model.isRetroArchModule) || (model.section == .library && !model.libraryPath.isEmpty)
    let showsGridHeader = model.section == .home
      || (!model.search.isEmpty && !model.hasBilibiliTabs)
      || (model.section == .library && (!model.libraryPath.isEmpty || model.libraryBrowseOptions.kind != .all || !model.filtered.isEmpty))
    return LazyVStack(alignment: .leading, spacing: 18) {
      if showsGridHeader {
        HStack(alignment: .firstTextBaseline) {
          if model.section == .home {
            Text(L("影片库")).font(.system(size: 24, weight: .bold)).tracking(-0.5)
          } else if !model.search.isEmpty {
            Text(L("搜索结果")).font(.system(size: 22, weight: .bold))
          } else if model.section == .library && !model.libraryPath.isEmpty {
            Text(L("剧集")).font(.system(size: 22, weight: .bold))
          } else if model.section == .library && model.libraryBrowseOptions.kind != .all {
            Text(model.libraryBrowseOptions.kind.title).font(.system(size: 22, weight: .bold))
          }
          Spacer()
          if model.section == .library && model.libraryPath.isEmpty {
            let parts = [L("\(model.filtered.count) 项")]
              + (model.libraryBrowseOptions.kind == .all ? [] : [model.libraryBrowseOptions.kind.title])
              + [model.libraryBrowseOptions.orderSummary]
            Text(parts.joined(separator: " · ")).font(.system(size: 15)).foregroundStyle(.secondary)
          }
        }
      }
      if model.filtered.isEmpty, !model.loading, model.section != .bilibili || model.moduleLoadFailure == nil {
        if model.isRetroArchModule {
          let installed = model.retroArchSnapshot.appURL != nil
          ContentUnavailableView(
            !installed ? L("尚未安装 RetroArch")
              : (model.search.isEmpty ? L("尚未发现复古游戏") : L("没有匹配的游戏")),
            systemImage: "arcade.stick.console",
            description: Text(!installed
              ? L("可前往 retroarch.com 下载 macOS Metal 版，或运行 brew install --cask retroarch-metal；安装后点击右上角「打开 RetroArch」即可下载 PPSSPP 等核心并畅玩。")
              : (model.search.isEmpty
                ? L("可在 RetroArch 中扫描游戏生成播放列表，或点击右上角「ROM 目录」添加包含 PSP / PS1 / GBA / SNES 等 ROM 的文件夹。")
                : L("换个关键词再试试。")))
          ).frame(maxWidth: .infinity, minHeight: 300)
        } else {
          if model.hasBilibiliTabs && model.bilibiliChannel == .search && model.search.isEmpty {
            VStack(spacing: 16) {
              Image(systemName: "magnifyingglass")
                .font(.system(size: 46, weight: .light))
                .foregroundStyle(.secondary)
              Text(L("搜索哔哩哔哩"))
                .font(.system(size: 24, weight: .bold))
              Text(L("在上方「搜索」标签按确认键，或直接用手机输入关键词开始搜索"))
                .font(.system(size: 16))
                .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 300)
          } else {
            ContentUnavailableView(
              model.moduleNeedsLogin && model.section == .bilibili
                ? L("登录\(model.moduleTitle)") : LT(model.section == .library && model.libraryPath.isEmpty && !model.libraryCatalog.root.isEmpty ? "当前分类没有匹配内容" : (model.search.isEmpty ? "还没有内容" : "没有匹配的影片")),
              systemImage: model.moduleNeedsLogin && model.section == .bilibili ? "qrcode" : "film")
              .frame(maxWidth: .infinity, minHeight: 300)
          }
        }
      }
      LazyVStack(alignment: .leading, spacing: 24) {
      ForEach(Array(model.mediaRows.enumerated()), id: \.offset) { row, items in
        HStack(alignment: .top, spacing: 24) {
          ForEach(Array(items.enumerated()), id: \.element.id) { col, item in
            let singleEpisode = model.libraryCatalog.singlePlayableEpisode(of: item)
            let videoItem = singleEpisode ?? item
            let cardSelected = model.focus.row == row + model.mediaFocusOffset && model.focus.column == col
            TVButton(
              selected: cardSelected,
              showsFocusRing: false,
              action: { model.activateCard(item) },
              hover: {
                model.focus.select(row: row + model.mediaFocusOffset, column: col)
              }
            ) {
              let isIconFolder = item.isFolder && item.poster == nil
              let isPhotoWallItem = model.isPhotosModule && !item.isFolder
              let photoAssetKind = item.reference.flatMap { ApplePhotosLibrary.AssetKind.parse($0) }
              Group {
                if isIconFolder {
                  TVFolderTile(title: item.title, selected: cardSelected, pinned: item.subtitle == "已置顶")
                    .anchorPreference(key: MediaTitleAnchorKey.self, value: .bounds) { anchor in
                      model.focus.row == row + model.mediaFocusOffset && model.focus.column == col ? [item.id: anchor] : [:]
                    }
                    .scaleEffect(cardSelected && !reduceMotion ? 1.035 : 1)
                    .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.84), value: cardSelected)
                    .frame(width: cardWidth)
                } else {
              VStack(alignment: .leading, spacing: 0) {
                let cardHeight: CGFloat = model.isMusicModule ? cardWidth : (model.isPhotosModule ? max(120, cardWidth * 0.78) : (landscape ? max(100, cardWidth * 9 / 16) : max(200, cardWidth * 1.5)))
                Group {
                    ZStack {
                      if item.isLibraryCollection && singleEpisode == nil && item.poster == nil {
                        LinearGradient(
                          colors: [
                            Color(red: 0.13, green: 0.16, blue: 0.22),
                            Color(red: 0.08, green: 0.10, blue: 0.14)
                          ],
                          startPoint: .topLeading,
                          endPoint: .bottomTrailing)
                        Image(systemName: "tv").font(.system(size: 40, weight: .light))
                          .foregroundStyle(.white.opacity(0.35))
                      } else {
                        Artwork(address: singleEpisode?.poster ?? item.poster,
                          fallbackAddress: videoItem.localMetadata?.seriesPoster ?? item.localMetadata?.seriesPoster,
                          placeholder: item.source == "mtv.retroarch" ? "arcade.stick.console.fill" : item.source == "mtv.moonlight" ? (item.reference == "action:add-host" ? "plus.circle.fill" : item.reference == "action:open" ? "play.tv.fill" : "gamecontroller.fill") : item.source == "mtv.iptv" ? "tv.fill" : item.source == "mtv.youtube" ? "play.rectangle.fill" : (item.kind == .photo || model.isPhotosModule) ? "photo.on.rectangle.angled" : (item.kind == .audio || model.isMusicModule || item.source == "mtv.netease") ? "music.note" : "film",
                          videoURL: videoItem.source == "local" && videoItem.localMetadata?.sourceReachable != false ? videoItem.url.flatMap(URL.init(string:)) : nil,
                          fitContent: item.source == "mtv.iptv")
                      }
                    }.frame(height: cardHeight)
                      .clipShape(RoundedRectangle(cornerRadius: 16))
                      .overlay(alignment: .bottomLeading) {
                        if item.localMetadata?.sourceReachable == false {
                          Label(L("片源离线"), systemImage: "externaldrive.badge.exclamationmark")
                            .font(.system(size: 11, weight: .semibold)).padding(8)
                            .background(.ultraThinMaterial, in: Capsule()).padding(9)
                        }
                      }
                      .overlay(alignment: .topTrailing) {
                        if item.isLibraryCollection && singleEpisode == nil {
                          Text(item.kind == .series ? "剧集" : item.kind == .versions ? "多版本" : item.kind == .extras ? "附加内容" : "季").font(
                            .system(size: 12, weight: .semibold)
                          )
                          .padding(.horizontal, 10).padding(.vertical, 6).background(
                            .ultraThinMaterial, in: Capsule()
                          ).padding(9)
                        }
                      }
                      .overlay(alignment: .topLeading) {
                        if item.localMetadata?.metadataReadFailed == true {
                          Text(L("资料待更新")).font(.system(size: 11, weight: .medium)).padding(8)
                            .background(.black.opacity(0.8), in: Capsule()).padding(8)
                        }
                      }
                      .overlay { photoAssetBadges(photoAssetKind) }
                      .overlay(alignment: .bottom) {
                        if let progress = model.libraryCardProgress(for: item) {
                          GeometryReader { bar in
                            ZStack(alignment: .leading) {
                              Rectangle().fill(.black.opacity(0.45))
                              Rectangle().fill(.white.opacity(0.92)).frame(width: bar.size.width * progress)
                            }
                          }.frame(height: 4)
                        }
                      }
                      .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                          .strokeBorder(Color.white.opacity(cardSelected ? 0.94 : 0), lineWidth: 3)
                      )
                }
                  .brightness(cardSelected ? 0.05 : 0)
                  .scaleEffect(cardSelected && !reduceMotion ? 1.05 : 1)
                  .shadow(color: .white.opacity(!isIconFolder && cardSelected ? 0.18 : 0), radius: 14)
                  .shadow(color: .black.opacity(!isIconFolder && cardSelected ? 0.55 : 0), radius: 22, y: 10)
                  .animation(reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.82), value: cardSelected)
                if !isPhotoWallItem {
                VStack(alignment: .leading, spacing: 7) {
                  let isQuarkItem = model.section == .bilibili && model.activePlugin?.id == "mtv.quark"
                  Group {
                    if isQuarkItem {
                      MarqueeText(text: item.title, font: .system(size: 16, weight: .semibold), active: cardSelected)
                    } else {
                      Text(item.title).font(.system(size: 16, weight: .semibold))
                        .multilineTextAlignment(.leading)
                        .lineLimit(2, reservesSpace: true)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                  }
                    .anchorPreference(key: MediaTitleAnchorKey.self, value: .bounds) { anchor in
                      model.focus.row == row + model.mediaFocusOffset && model.focus.column == col ? [item.id: anchor] : [:]
                    }
                  if !item.subtitle.isEmpty {
                    Text(item.subtitle).font(.system(size: 12)).foregroundStyle(.secondary)
                      .lineLimit(1)
                  }
                }.padding(.horizontal, 3).padding(.top, 11)
                }
              }.padding(.bottom, isPhotoWallItem ? 0 : 7).frame(width: cardWidth)
                }
              }
            }
            .contextMenu {
              let quickActions = model.itemActionOptions(for: item)
              if !quickActions.isEmpty {
                Button {
                  model.focus.select(row: row + model.mediaFocusOffset, column: col)
                  model.presentItemActions(for: item)
                } label: {
                  Label(L("管理条目…"), systemImage: "ellipsis.circle")
                }
                Divider()
                ForEach(quickActions) { option in
                  Button(role: option.isDestructive ? .destructive : nil) {
                    model.focus.select(row: row + model.mediaFocusOffset, column: col)
                    if option.isDestructive || option.kind == .bilibiliFavorites {
                      model.presentItemActions(for: item, triggering: option)
                    } else {
                      model.executeItemAction(option, for: item)
                    }
                  } label: {
                    Label(option.title, systemImage: option.symbol)
                  }
                }
              }
            }
          }
          Spacer(minLength: 0)
        }.id("row-\(row + model.mediaFocusOffset)")
      }
      }
      if model.hasContextSidebar && model.mediaRows.isEmpty && !model.moduleHasFooter && !model.loading {
        let selected = model.focus.row == model.mediaFocusOffset && model.focus.column == 0
        let emptyTitle = (model.section == .library && !model.hasLibrarySource)
          ? L("添加媒体来源")
          : L("展开左侧菜单调整筛选或搜索")
        let emptySymbol = (model.section == .library && !model.hasLibrarySource)
          ? "plus.circle"
          : "sidebar.left"
        TVButton(
          selected: selected,
          action: {
            model.focus.select(row: model.mediaFocusOffset, column: 0)
            model.activate()
          },
          hover: { model.focus.select(row: model.mediaFocusOffset, column: 0) }
        ) {
          Label(emptyTitle, systemImage: emptySymbol)
            .font(.system(size: 18, weight: .semibold))
            .padding(.horizontal, 26)
            .padding(.vertical, 16)
            .background(.primary.opacity(0.08), in: Capsule())
        }
        .padding(.top, 40)
        .frame(maxWidth: .infinity, alignment: .center)
        .id("row-\(model.mediaFocusOffset)")
      }
      if model.section == .bilibili, model.moduleHasFooter {
        if let failure = model.moduleLoadFailure {
          VStack(alignment: .leading, spacing: 12) {
            Label(model.online.isEmpty ? "暂时无法加载" : "更多内容未能加载", systemImage: "wifi.exclamationmark")
              .font(.system(size: 25, weight: .semibold))
            Text(failure.message).font(.system(size: 17)).foregroundStyle(.secondary).lineLimit(4)
          }.padding(.vertical, 20)
        }
        if model.moduleLoadFailure != nil { TVButton(
          selected: model.focus.row == model.mediaFocusOffset + model.mediaRows.count,
          action: {
            model.focus.select(row: model.mediaFocusOffset + model.mediaRows.count, column: 0)
            model.activate()
          }, hover: { model.focus.select(row: model.mediaFocusOffset + model.mediaRows.count, column: 0) }
        ) {
          Label(L("重试加载"), systemImage: "arrow.clockwise").font(.system(size: 19, weight: .medium)).padding(
            22
          ).frame(maxWidth: .infinity)
        }.id("row-\(model.mediaFocusOffset + model.mediaRows.count)")
        } else if model.moduleNeedsLogin && model.online.isEmpty { TVButton(
          selected: model.focus.row == model.mediaFocusOffset + model.mediaRows.count,
          action: {
            model.focus.select(row: model.mediaFocusOffset + model.mediaRows.count, column: 0)
            model.activate()
          }, hover: { model.focus.select(row: model.mediaFocusOffset + model.mediaRows.count, column: 0) }
        ) {
          Label(L("登录\(model.moduleTitle)"), systemImage: "person.crop.circle.badge.checkmark").font(.system(size: 19, weight: .medium)).padding(
            22
          ).frame(maxWidth: .infinity)
        }.id("row-\(model.mediaFocusOffset + model.mediaRows.count)")
        } else {
          HStack(spacing: 12) { ProgressView(); Text(L("正在加载更多视频…")).foregroundStyle(.secondary) }
            .padding(28).frame(maxWidth: .infinity)
            .onScrollVisibilityChange(threshold: 0.1) { visible in if visible { model.loadMoreModuleIfNeeded() } }
            .id("next-" + (model.moduleNextPage ?? ""))
        }
      }
    }
  }
  @ViewBuilder
  private func photoAssetBadges(_ kind: ApplePhotosLibrary.AssetKind?) -> some View {
    if let kind {
      ZStack {
        if kind.isLivePhoto {
          VStack {
            HStack {
              HStack(spacing: 4) {
                Image(systemName: "livephoto").font(.system(size: 11, weight: .semibold))
                Text(L("实况")).font(.system(size: 11, weight: .semibold))
              }
              .foregroundStyle(.white)
              .padding(.horizontal, 9).padding(.vertical, 5)
              .background(.black.opacity(0.55), in: Capsule())
              .padding(9)
              Spacer()
            }
            Spacer()
          }
        }
        if let dur = kind.durationSeconds {
          VStack {
            Spacer()
            HStack {
              Spacer()
              HStack(spacing: 4) {
                Image(systemName: "play.fill").font(.system(size: 9, weight: .bold))
                Text(ApplePhotosLibrary.formatDuration(dur)).font(.system(size: 12, weight: .semibold).monospacedDigit())
              }
              .foregroundStyle(.white)
              .padding(.horizontal, 9).padding(.vertical, 4)
              .background(.black.opacity(0.65), in: Capsule())
              .padding(9)
            }
          }
        }
      }
    }
  }
  private var retroArchSystemBar: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: 10) {
        ForEach(Array(model.retroArchSystems.enumerated()), id: \.element) { index, system in
          let title = system.isEmpty ? L("全部") : system
          let active = model.retroArchSelectedSystem == system
          let focused = model.focus.row == model.bilibiliChannelRow && model.focus.column == index
          Button {
            model.focus.select(row: model.bilibiliChannelRow, column: index)
            model.selectRetroArchSystem(system)
          } label: {
            Text(title)
              .font(.system(size: 16, weight: active || focused ? .semibold : .medium))
              .foregroundStyle(focused ? Color.black : (active ? Color.primary : Color.secondary))
              .padding(.horizontal, 18).padding(.vertical, 9)
              .background(
                focused ? Color.white : (active ? Color.primary.opacity(0.16) : Color.primary.opacity(0.06)),
                in: Capsule())
          }
          .buttonStyle(.plain)
          .focusable(false)
          .tvPointerFocus { model.focus.select(row: model.bilibiliChannelRow, column: index) }
        }
      }.padding(.vertical, 2)
    }.id("row-\(model.bilibiliChannelRow)")
  }

  private func framelessIconTile(
    title: String,
    icon: NSImage?,
    fallbackSymbol: String,
    fallbackColors: [Color],
    unavailable: Bool = false,
    selected: Bool,
    action: @escaping () -> Void,
    hover: @escaping () -> Void
  ) -> some View {
    let focusRingColor: Color = Color.primary.opacity(0.90)
    let glowColor: Color = Color.primary.opacity(selected ? 0.22 : 0)
    return TVButton(
      selected: selected,
      showsFocusRing: false,
      action: action,
      hover: hover
    ) {
      VStack(spacing: 12) {
        ZStack {
          if let icon {
            Image(nsImage: icon)
              .resizable()
              .interpolation(.high)
              .scaledToFit()
              .frame(width: 88, height: 88)
          } else {
            ZStack {
              RoundedRectangle(cornerRadius: 21, style: .continuous)
                .fill(
                  LinearGradient(
                    colors: fallbackColors,
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                  )
                )
              Image(systemName: fallbackSymbol)
                .font(.system(size: 36, weight: .semibold))
                .foregroundStyle(.white)
            }
            .frame(width: 84, height: 84)
          }
        }
        .frame(width: 100, height: 100)
        .overlay(
          RoundedRectangle(cornerRadius: 25, style: .continuous)
            .strokeBorder(focusRingColor.opacity(selected ? 1 : 0), lineWidth: 2.5)
        )
        .scaleEffect(selected && !reduceMotion ? 1.10 : 1.0)
        .shadow(color: glowColor, radius: 14)
        .shadow(color: .black.opacity(selected ? 0.42 : 0.22), radius: selected ? 16 : 8, y: selected ? 8 : 4)
        .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.80), value: selected)

        VStack(spacing: 2) {
          Text(title)
            .font(.system(size: 15, weight: selected ? .bold : .medium))
            .foregroundStyle(Color.primary.opacity(selected ? 1.0 : 0.84))
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .center)
          if unavailable {
            Text(L("开发中"))
              .font(.system(size: 11))
              .foregroundStyle(.secondary)
          }
        }
      }
      .padding(.vertical, 6)
      .frame(maxWidth: .infinity)
    }
  }

  private func pluginFramelessTile(_ plugin: PluginRecord, row: Int, column: Int) -> some View {
    let presentation = plugin.manifest.presentation
    let tint: Color =
      switch presentation?.tint {
      case "pink": .pink
      case "cyan": .cyan
      case "blue": .blue
      case "purple": .purple
      default: .indigo
      }
    let selected = model.focus.row == row && model.focus.column == column
    return framelessIconTile(
      title: plugin.title,
      icon: BrandIcon.image(for: plugin),
      fallbackSymbol: presentation?.symbol ?? "puzzlepiece.extension",
      fallbackColors: [tint, tint.opacity(0.65)],
      unavailable: !plugin.isAvailable,
      selected: selected,
      action: { model.openModule(plugin) },
      hover: { model.focus.select(row: row, column: column) }
    )
  }

  private func pluginGridRowView(rowIndex: Int, rowItems: [PluginRecord]) -> some View {
    let focusRow = rowIndex + 1
    return HStack(alignment: .top, spacing: 22) {
      ForEach(Array(rowItems.enumerated()), id: \.element.id) { colIndex, plugin in
        pluginFramelessTile(plugin, row: focusRow, column: colIndex)
      }
      if rowItems.count < 6 {
        ForEach(0..<(6 - rowItems.count), id: \.self) { _ in
          Color.clear.frame(maxWidth: .infinity)
        }
      }
    }
    .id("row-\(focusRow)")
  }

  private var extensionsPluginSection: some View {
    let rows = model.appPluginRows
    return VStack(alignment: .leading, spacing: 14) {
      HStack(alignment: .firstTextBaseline) {
        Text(L("插件")).font(.system(size: 22, weight: .bold)).tracking(-0.4)
        Spacer()
        Text(L("\(model.appPlugins.count) 个插件"))
          .font(.system(size: 15)).foregroundStyle(.secondary)
      }
      VStack(alignment: .leading, spacing: 22) {
        ForEach(Array(rows.enumerated()), id: \.offset) { rowIndex, rowItems in
          pluginGridRowView(rowIndex: rowIndex, rowItems: rowItems)
        }
      }
      .padding(.vertical, 6)
    }
  }

  private func installedAppRowView(rowIndex: Int, apps: [InstalledMacApp]) -> some View {
    let focusRow = rowIndex + model.installedAppFocusOffset
    return HStack(alignment: .top, spacing: 22) {
      ForEach(Array(apps.enumerated()), id: \.element.id) { colIndex, app in
        let selected = model.focus.row == focusRow && model.focus.column == colIndex
        framelessIconTile(
          title: app.name,
          icon: BrandIcon.appIcon(forPath: app.path),
          fallbackSymbol: "app.fill",
          fallbackColors: [.gray, .secondary],
          selected: selected,
          action: { model.launchInstalledApp(app) },
          hover: { model.focus.select(row: focusRow, column: colIndex) }
        )
        .contextMenu {
          Button { model.launchInstalledApp(app) } label: { Label(L("打开应用"), systemImage: "play.fill") }
          Button {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: app.path)])
          } label: {
            Label(L("在访达中显示"), systemImage: "folder")
          }
        }
      }
      if apps.count < 6 {
        ForEach(0..<(6 - apps.count), id: \.self) { _ in
          Color.clear.frame(maxWidth: .infinity)
        }
      }
    }
    .id("row-\(focusRow)")
  }

  var extensions: some View {
    VStack(alignment: .leading, spacing: 30) {
      extensionsPluginSection
      VStack(alignment: .leading, spacing: 14) {
        HStack(alignment: .firstTextBaseline) {
          Text(L("原生应用")).font(.system(size: 22, weight: .bold)).tracking(-0.4)
          Spacer()
          Text(L("\(model.installedApps.count) 个应用"))
            .font(.system(size: 15)).foregroundStyle(.secondary)
        }
        if model.installedApps.isEmpty {
          ContentUnavailableView(L("正在读取原生应用"), systemImage: "square.grid.2x2")
            .frame(maxWidth: .infinity, minHeight: 200)
        } else {
          LazyVStack(alignment: .leading, spacing: 22) {
            ForEach(Array(model.installedAppRows.enumerated()), id: \.offset) { rowIndex, apps in
              installedAppRowView(rowIndex: rowIndex, apps: apps)
            }
          }
        }
      }
    }
  }
  private func scrollContent(using scroll: ScrollViewProxy, animated: Bool) {
    let apply = {
      let row = model.focus.row
      if model.section == .settings {
        if row == 0 || model.settingsSidebarFocus || model.focus.column == 0 {
          scroll.scrollTo("top", anchor: .top)
        } else {
          scroll.scrollTo("setting-\(model.settingsGroup)-\(model.focus.column)", anchor: nil)
        }
        return
      }
      let anchorTop: Bool = {
        if row == 0 { return true }
        if model.section == .home { return row == 1 }
        if model.section == .extensions { return row <= 1 }
        return row <= model.mediaFocusOffset
      }()
      if anchorTop {
        scroll.scrollTo("top", anchor: .top)
      } else {
        scroll.scrollTo("row-\(row)", anchor: .center)
      }
    }
    if animated && !reduceMotion {
      withAnimation(.easeInOut(duration: 0.28)) { apply() }
    } else {
      apply()
    }
  }
  var settings: some View { TVSettings(model: model) }
  @ViewBuilder var libraryIndexStatus: some View {
    if !model.libraryStatus.isEmpty {
      Text(model.libraryStatus).font(.system(size: 16)).foregroundStyle(.secondary)
    }
    if let date = model.libraryIndexedAt {
      Text(L("上次完整扫描：") + date.formatted(date: .abbreviated, time: .shortened))
        .font(.system(size: 14)).foregroundStyle(.secondary)
    }
    if let error = model.libraryIndexError {
      Text(L("索引未保存或无法恢复：") + error).font(.system(size: 15)).foregroundStyle(.orange)
    }
  }
  func toastOverlay(_ text: String) -> some View {
    VStack {
      Spacer()
      HStack(spacing: 10) {
        Image(systemName: "checkmark.circle.fill")
          .font(.system(size: 16, weight: .semibold))
          .foregroundStyle(.white)
        Text(text)
          .font(.system(size: 16, weight: .semibold))
          .foregroundStyle(.white)
      }
      .padding(.horizontal, 22)
      .padding(.vertical, 13)
      .background { Capsule().fill(.black.opacity(0.62)).tvGlass(radius: 999) }
      .overlay(Capsule().strokeBorder(.white.opacity(0.22), lineWidth: 1))
      .shadow(color: .black.opacity(0.45), radius: 18, y: 8)
      .padding(.bottom, 42)
    }
    .allowsHitTesting(false)
    .transition(.opacity)
  }
  func noticeOverlay(_ text: String) -> some View {
    ZStack {
      TVPopupBackdrop()
      VStack(alignment: .leading, spacing: 26) {
        Label(L("提示"), systemImage: "info.circle").font(.title2.bold()).foregroundStyle(accent)
        Text(text).font(.system(size: 21)).lineSpacing(8).fixedSize(
          horizontal: false, vertical: true)
        TVButton(selected: true, action: { model.notice = nil }, hover: {}) {
          Text(L("知道了")).font(.system(size: 18, weight: .semibold))
            .padding(.horizontal, 34).padding(.vertical, 14)
        }
      }.padding(40).frame(maxWidth: 760).tvPopupSurface(radius: 28)
    }
  }
}

struct DetailView: View {
  @ObservedObject var model: AppModel
  let item: MediaItem
  var body: some View {
    ZStack(alignment: .bottomLeading) {
      ink.ignoresSafeArea()
      Artwork(primaryAddresses: backdrops, fallbackAddress: item.poster ?? item.localMetadata?.seriesPoster, fallbackBlur: 18).ignoresSafeArea()
      LinearGradient(
        colors: [.black.opacity(0.1), ink.opacity(0.35), ink], startPoint: .top, endPoint: .bottom
      ).ignoresSafeArea()
      LinearGradient(
        colors: [.black.opacity(0.65), .clear], startPoint: .leading, endPoint: .trailing
      ).ignoresSafeArea()
      let hasShelf = model.detailShelf.hasShelfItems || model.detailShelf.loading
      VStack(alignment: .leading, spacing: hasShelf ? 14 : 22) {
        Spacer(minLength: hasShelf ? 24 : 40)
        let eyebrow: String = {
          let source = model.sourceTitle(for: item)
          if let seriesTitle = model.detailShelf.seriesItem?.title,
            !seriesTitle.isEmpty, seriesTitle != item.title {
            return source + " · " + seriesTitle
          }
          return source
        }()
        Text(eyebrow).font(.system(size: 15, weight: .semibold))
          .foregroundStyle(.white.opacity(0.7))
        Text(item.title).font(.system(size: hasShelf ? 44 : 56, weight: .bold)).tracking(hasShelf ? -1.2 : -1.8)
          .lineLimit(2).minimumScaleFactor(0.7).allowsTightening(true).frame(
          maxWidth: 880, alignment: .leading)
        if !item.subtitle.isEmpty {
          Text(item.subtitle).font(.system(size: 16, weight: .medium)).foregroundStyle(
            .white.opacity(0.65))
        }
        if let record = model.resumeRecord(for: item), record.resumablePosition > 0 {
          VStack(alignment: .leading, spacing: 8) {
            Text(L("上次看到 \(resumeClock(record.position))")).font(.system(size: 15, weight: .medium)).foregroundStyle(.secondary)
            if let length = record.duration {
              ProgressView(value: min(record.position, length), total: length).tint(.white).frame(width: 300)
            }
          }
        }
        HStack(spacing: 16) {
          ForEach(Array(model.detailControls(for: item).enumerated()), id: \.element) { index, control in
            detailButton(control, index: index)
          }
        }.padding(.vertical, hasShelf ? 4 : 10)
        if !item.overview.isEmpty {
          Text(item.overview).font(.system(size: hasShelf ? 16 : 18)).foregroundStyle(.white.opacity(0.76))
            .lineSpacing(5).lineLimit(hasShelf ? 2 : 3).frame(maxWidth: 820, alignment: .leading)
        }
        if item.localMetadata?.metadataReadFailed == true {
          Label(L("部分资料待更新"), systemImage: "exclamationmark.circle")
            .font(.system(size: 14)).foregroundStyle(.orange)
        }
        DetailCollectionShelfView(model: model, shelf: model.detailShelf, currentItem: item)
        if !hasShelf, let address = item.metadataAttribution, let url = URL(string: address) {
          Link(url.host?.contains("tvmaze") == true ? "TVmaze" : "TMDB", destination: url)
            .font(.system(size: 13)).foregroundStyle(.white.opacity(0.45))
        }
      }.padding(.horizontal, 64).padding(.bottom, hasShelf ? 36 : 65)
    }
  }
  func resumeClock(_ value: Double) -> String {
    guard value.isFinite, value >= 0, value < Double(Int.max) else { return "--:--" }
    let seconds = Int(value)
    return seconds >= 3600 ? String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
      : String(format: "%02d:%02d", seconds / 60, seconds % 60)
  }
  @ViewBuilder func detailButton(_ control: AppModel.DetailControl, index: Int) -> some View {
    if control == .play {
      Button { model.performDetailControl(control, item: item) } label: {
            Label(model.loading ? L("加载中…") : ((model.resumeRecord(for: item)?.resumablePosition ?? 0) > 0 ? L("继续播放") : L("播放")), systemImage: "play.fill")
              .font(.system(size: 19, weight: .semibold)).foregroundStyle(.black)
              .padding(.horizontal, 45).padding(.vertical, 20).background(.white, in: Capsule())
          }.buttonStyle(.plain).focusable(false)
          .overlay(
            Capsule().strokeBorder(.white.opacity(model.detailShelf.focusedRegion == .actions && model.detailAction == index ? 0.95 : 0), lineWidth: 2.5)
          )
          .shadow(
            color: .white.opacity(model.detailShelf.focusedRegion == .actions && model.detailAction == index ? 0.3 : 0), radius: 20
          )
          .tvPointerFocus { model.detailShelf.focusedRegion = .actions; model.detailAction = index }
    } else if control == .close {
      TVButton(selected: model.detailShelf.focusedRegion == .actions && model.detailAction == index,
        action: { model.detailShelf.focusedRegion = .actions; model.performDetailControl(control, item: item) },
        hover: { model.detailShelf.focusedRegion = .actions; model.detailAction = index }) {
        Label(L("返回"), systemImage: "arrow.uturn.backward")
          .font(.system(size: 18, weight: .medium))
          .padding(.horizontal, 20).padding(.vertical, 16)
      }
    } else {
      TVButton(selected: model.detailShelf.focusedRegion == .actions && model.detailAction == index, action: { model.detailShelf.focusedRegion = .actions; model.performDetailControl(control, item: item) },
        hover: { model.detailShelf.focusedRegion = .actions; model.detailAction = index }) {
        switch control {
        case .restart: Label(L("从头播放"), systemImage: "arrow.counterclockwise").font(.system(size: 18, weight: .medium)).padding(.horizontal, 20).padding(.vertical, 16)
        case .metadata: Label(L("匹配信息"), systemImage: "wand.and.stars").font(.system(size: 18, weight: .medium)).padding(.horizontal, 20).padding(.vertical, 16)
        case .collection: Label(L("选集"), systemImage: "list.bullet.rectangle").font(.system(size: 18, weight: .medium)).padding(.horizontal, 20).padding(.vertical, 16)
        case .watchlist: Label(model.watchlist.contains(item) ? L("已想看") : L("想看"), systemImage: model.watchlist.contains(item) ? "checkmark" : "plus").font(.system(size: 18, weight: .medium)).padding(.horizontal, 20).padding(.vertical, 16)
        case .delete: Label(L("删除"), systemImage: "trash").font(.system(size: 18, weight: .medium)).foregroundStyle(.red.opacity(0.92)).padding(.horizontal, 20).padding(.vertical, 16)
        case .actions: Label(L("管理"), systemImage: "ellipsis.circle").font(.system(size: 18, weight: .medium)).padding(.horizontal, 20).padding(.vertical, 16)
        default: EmptyView()
        }
      }
    }
  }
  var backdrops: [String] {
    guard let address = item.poster ?? item.localMetadata?.seriesPoster, let url = URL(string: address) else { return [] }
    return url.isFileURL
      ? LocalArtworkCandidates.backdrops(in: url.deletingLastPathComponent()).map(\.absoluteString)
      : [address]
  }
}

struct KeyboardScreen: View {
  @ObservedObject var model: AppModel
  private let contentWidth: CGFloat = 704
  private let keyGap: CGFloat = 7
  private let charKeyWidth: CGFloat = 64
  private let keyHeight: CGFloat = 46

  private var textBeforeCursor: String {
    let text = model.keyboardSecret ? model.keyboardDisplayText : model.inputText
    let clamped = min(max(0, model.inputCursorOffset), text.count)
    return String(text.prefix(clamped))
  }

  private var textAfterCursor: String {
    let text = model.keyboardSecret ? model.keyboardDisplayText : model.inputText
    let clamped = min(max(0, model.inputCursorOffset), text.count)
    return String(text.dropFirst(clamped))
  }

  private func actionKeyWidth(for key: String, rowCount: Int) -> CGFloat {
    if rowCount == 7 {
      switch key {
      case "中/英": return 78
      case "大小写": return 62
      case "符号": return 66
      case "空格": return 188
      case "退格": return 74
      case "清空": return 66
      case "完成": return 128
      default: return 80
      }
    }
    if rowCount == 6 {
      switch key {
      case "大小写": return 76
      case "符号": return 76
      case "空格": return 226
      case "退格": return 82
      case "清空": return 76
      case "完成": return 133
      default: return 90
      }
    }
    return floor((contentWidth - CGFloat(max(0, rowCount - 1)) * keyGap) / CGFloat(max(1, rowCount)))
  }

  private func keyLabel(_ key: String) -> String {
    if key == "符号" && model.keyboardSymbols { return "字母" }
    if key.count == 1 && key.rangeOfCharacter(from: .letters) != nil && !model.uppercase {
      return key.lowercased()
    }
    return LT(key)
  }

  private var modeBadgeText: String {
    if model.keyboardSymbols { return L("符号") }
    if model.keyboardSecret { return L("密码输入") }
    return model.chinese ? L("中文 · 拼音") : "English · \(model.uppercase ? "ABC" : "abc")"
  }



  private var phonePairingCard: some View {
    VStack(alignment: .leading, spacing: 22) {
      HStack(alignment: .firstTextBaseline) {
        Label(L("手机配对输入"), systemImage: "iphone.gen3.radiowaves.left.and.right")
          .font(.system(size: 23, weight: .bold))
        Spacer()

      }

      HStack(spacing: 28) {
        if let qr = model.phoneCompanion.qrCodeImage(size: 200) {
          Image(nsImage: qr)
            .interpolation(.none)
            .resizable()
            .frame(width: 188, height: 188)
            .padding(12)
            .background(.white, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }

        VStack(alignment: .leading, spacing: 14) {
          HStack(spacing: 10) {
            Text(L("配对码"))
              .font(.system(size: 14))
              .foregroundStyle(.secondary)
            Text(model.phoneCompanion.pin)
              .font(.system(size: 22, weight: .bold, design: .monospaced))
              .padding(.horizontal, 14)
              .padding(.vertical, 5)
              .background(Color.primary.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
          }

          VStack(alignment: .leading, spacing: 4) {
            Text(model.phoneCompanion.fixedURLString)
              .font(.system(size: 16, weight: .semibold, design: .monospaced))
            if let ipURL = model.phoneCompanion.backupIPURLString {
              Text(L("备用地址：") + ipURL)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(.secondary)
            }
          }
          .padding(.horizontal, 14)
          .padding(.vertical, 10)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

          Text(L("扫码一次并添加到手机主屏幕，之后打开图标即可直接输入。"))
            .font(.system(size: 13))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
    }
    .padding(28)
    .frame(width: 640)
    .fixedSize(horizontal: false, vertical: true)
    .tvPopupSurface(radius: 26)
  }

  private var headerRow: some View {
    HStack(alignment: .center) {
      Text(model.keyboardTitle)
        .font(.system(size: 22, weight: .bold))
      Spacer()
      Text(modeBadgeText)
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 11)
        .padding(.vertical, 4)
        .background(Color.primary.opacity(0.08), in: Capsule())
    }
  }

  private var inputTextFieldBox: some View {
    let textFocused = model.inputBarFocus == .textField
    let strokeColor: Color = textFocused ? Color.white.opacity(0.95) : Color.primary.opacity(0.10)
    return HStack(spacing: 10) {
      Image(systemName: model.keyboardSecret ? "lock.fill" : "magnifyingglass")
        .font(.system(size: 16, weight: .medium))
        .foregroundStyle(textFocused ? .primary : .secondary)
      ZStack(alignment: .leading) {
        if !model.keyboardSecret {
          SystemTextInput(model: model).id(model.keyboardSession)
            .frame(maxWidth: .infinity)
            .frame(height: 32)
        } else {
          secretTextDisplay(textFocused: textFocused)
        }
        if !model.keyboardSecret && model.inputText.isEmpty && model.composing.isEmpty && !model.systemHasMarkedText {
          Text(L("搜索或输入内容"))
            .font(.system(size: 18))
            .foregroundStyle(Color.secondary)
            .allowsHitTesting(false)
        }
      }
    }
    .padding(.horizontal, 16)
    .frame(maxWidth: .infinity)
    .frame(height: 50)
    .background(
      Color.primary.opacity(textFocused ? 0.14 : 0.08),
      in: RoundedRectangle(cornerRadius: 13, style: .continuous)
    )
    .overlay(
      RoundedRectangle(cornerRadius: 13, style: .continuous)
        .strokeBorder(strokeColor, lineWidth: textFocused ? 2 : 1)
    )
    .contentShape(Rectangle())
    .onTapGesture {
      model.candidateFocus = false
      model.inputBarFocus = .textField
      model.inputCursorOffset = model.inputText.count
    }
  }

  private func secretTextDisplay(textFocused: Bool) -> some View {
    HStack(spacing: 0) {
      if model.inputText.isEmpty {
        if textFocused { Rectangle().fill(accent).frame(width: 2, height: 22) }
        Text(L("请输入")).foregroundStyle(.secondary)
      } else {
        Text(textBeforeCursor)
        if textFocused { Rectangle().fill(accent).frame(width: 2, height: 22).padding(.horizontal, 1) }
        Text(textAfterCursor)
      }
      Spacer(minLength: 0)
    }
    .font(.system(size: 21, weight: .medium))
    .lineLimit(1)
  }

  private var micInputButton: some View {
    let micFocused = model.inputBarFocus == .microphone
    let iconColor: Color = model.systemDictationActive
      ? .red
      : (micFocused ? Color(nsColor: .textBackgroundColor) : .primary)
    let textColor: Color = micFocused ? Color(nsColor: .textBackgroundColor) : .primary
    let bgColor: Color = micFocused ? Color.primary : Color.primary.opacity(0.11)
    return TVButton(
      selected: micFocused,
      showsFocusRing: false,
      action: { model.requestSystemDictation() },
      hover: {
        model.candidateFocus = false
        model.inputBarFocus = .microphone
      }
    ) {
      HStack(spacing: 6) {
        Image(systemName: model.systemDictationActive ? "stop.circle.fill" : "mic.fill")
          .font(.system(size: 15, weight: .semibold))
          .foregroundStyle(iconColor)
        Text(model.systemDictationActive ? L("停止") : L("语音"))
          .font(.system(size: 14, weight: .semibold))
      }
      .foregroundStyle(textColor)
      .padding(.horizontal, 15)
      .frame(height: 50)
      .background(bgColor, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
    }
  }

  private var phonePairingButton: some View {
    let pairFocused = model.inputBarFocus == .phonePairing
    let textColor: Color = pairFocused ? Color(nsColor: .textBackgroundColor) : .primary
    let bgColor: Color = pairFocused ? Color.primary : Color.primary.opacity(0.11)
    return TVButton(
      selected: pairFocused,
      showsFocusRing: false,
      action: {
        _ = model.stopSystemDictationIfActive()
        model.phonePairingTabVisible = true
      },
      hover: {
        model.candidateFocus = false
        model.inputBarFocus = .phonePairing
      }
    ) {
      HStack(spacing: 6) {
        Image(systemName: "qrcode").font(.system(size: 15, weight: .semibold))
        Text(L("手机配对")).font(.system(size: 14, weight: .semibold))
      }
      .foregroundStyle(textColor)
      .padding(.horizontal, 15)
      .frame(height: 50)
      .background(bgColor, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
    }
  }

  private var inputBarRow: some View {
    HStack(spacing: 8) {
      inputTextFieldBox
      if !model.keyboardSecret {
        micInputButton
      }
      phonePairingButton
    }
    .frame(width: contentWidth)
  }

  private func candidateButton(index: Int, candidate: String) -> some View {
    let candSelected = model.inputBarFocus == .none && model.candidateFocus && model.candidateIndex == index
    let textColor: Color = candSelected ? Color(nsColor: .textBackgroundColor) : .primary
    let bgColor: Color = candSelected ? Color.primary : Color.primary.opacity(0.08)
    let label = index < model.candidates.count ? candidate : LT(candidate)
    return TVButton(
      selected: candSelected,
      showsFocusRing: false,
      action: {
        model.inputBarFocus = .none
        model.candidateIndex = index
        model.commitCandidate()
      },
      hover: {
        model.inputBarFocus = .none
        model.candidateFocus = true
        model.candidateIndex = index
      }
    ) {
      Text(label)
        .font(.system(size: 16, weight: candSelected ? .bold : .medium))
        .foregroundStyle(textColor)
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(bgColor, in: Capsule())
    }
    .id(index)
  }

  private var candidateShelf: some View {
    ScrollViewReader { shelf in
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 8) {
          if !model.composing.isEmpty {
            Text(model.composing)
              .font(.system(size: 15, weight: .bold))
              .foregroundStyle(accent)
              .padding(.horizontal, 10)
              .padding(.vertical, 5)
              .background(accent.opacity(0.14), in: Capsule())
          }
          ForEach(Array(model.candidateActions.enumerated()), id: \.offset) { index, candidate in
            candidateButton(index: index, candidate: candidate)
          }

        }
      }
      .frame(width: contentWidth, height: 34)
      .onChange(of: model.candidateIndex) { _, index in
        withAnimation(.easeInOut(duration: 0.15)) { shelf.scrollTo(index, anchor: .center) }
      }
    }
  }

  @ViewBuilder
  private func keyCapContent(key: String, isBottom: Bool, keySelected: Bool) -> some View {
    if key == "退格" {
      Image(systemName: "delete.left.fill").font(.system(size: 18, weight: .medium))
    } else if key == "大小写" {
      Image(systemName: model.uppercase ? "shift.fill" : "shift").font(.system(size: 17, weight: .semibold))
    } else if key == "空格" {
      Text(L("空格")).font(.system(size: 15, weight: keySelected ? .bold : .medium))
    } else if key == "完成" {
      HStack(spacing: 5) {
        Image(systemName: "checkmark").font(.system(size: 14, weight: .bold))
        Text(L("完成")).font(.system(size: 16, weight: .bold))
      }
    } else {
      Text(keyLabel(key))
        .font(.system(size: isBottom ? 15 : 20, weight: keySelected ? .bold : .medium))
    }
  }

  private func keyButton(row: Int, col: Int, key: String, keysCount: Int, isBottom: Bool) -> some View {
    let keySelected = model.inputBarFocus == .none && !model.candidateFocus
      && model.keyboardFocus.row == row && model.keyboardFocus.column == col
    let isDone = isBottom && key == "完成"
    let w: CGFloat = isBottom
      ? actionKeyWidth(for: key, rowCount: keysCount)
      : (keysCount > 10 ? floor((contentWidth - CGFloat(keysCount - 1) * keyGap) / CGFloat(keysCount)) : charKeyWidth)
    let fgColor: Color = keySelected
      ? Color(nsColor: .textBackgroundColor)
      : (isDone ? Color.white : .primary)
    let bgColor: Color = keySelected
      ? Color.primary
      : (isDone ? accent.opacity(0.88) : Color.primary.opacity(isBottom ? 0.13 : 0.085))
    return TVButton(
      selected: keySelected,
      showsFocusRing: false,
      action: {
        model.inputBarFocus = .none
        model.pressKey(key)
      },
      hover: {
        model.inputBarFocus = .none
        model.candidateFocus = false
        model.keyboardFocus.select(row: row, column: col)
      }
    ) {
      keyCapContent(key: key, isBottom: isBottom, keySelected: keySelected)
        .foregroundStyle(fgColor)
        .frame(width: w, height: keyHeight)
        .background(bgColor, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
          RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(Color.white.opacity(keySelected ? 0 : 0.07), lineWidth: 0.5)
        )
        .scaleEffect(keySelected ? 1.05 : 1)
        .shadow(color: .black.opacity(keySelected ? 0.35 : 0), radius: 10, y: 4)
        .animation(.spring(response: 0.2, dampingFraction: 0.82), value: keySelected)
    }
  }

  private var keyGrid: some View {
    VStack(spacing: keyGap) {
      ForEach(Array(model.keyboardRows.enumerated()), id: \.offset) { row, keys in
        let isBottom = row == model.keyboardRows.count - 1
        HStack(spacing: keyGap) {
          ForEach(Array(keys.enumerated()), id: \.offset) { col, key in
            keyButton(row: row, col: col, key: key, keysCount: keys.count, isBottom: isBottom)
          }
        }
        .frame(width: contentWidth, alignment: .center)
      }
    }
  }

  private var keyboardCard: some View {
    VStack(alignment: .leading, spacing: 14) {
      headerRow
      inputBarRow
      candidateShelf
      keyGrid
    }
    .padding(28)
    .frame(width: contentWidth + 56)
    .fixedSize(horizontal: false, vertical: true)
    .tvPopupSurface(radius: 26)
  }

  var body: some View {
    ZStack {
      TVPopupBackdrop()
      if model.phonePairingTabVisible {
        phonePairingCard
      } else {
        keyboardCard
      }
    }
  }
}
struct NativePlayer: NSViewRepresentable {
  let player: AVPlayer
  let range: VideoRangeChoice
  var onReady: ((AVPlayer) -> Void)? = nil
  final class Coordinator { var observation: NSKeyValueObservation? }
  func makeCoordinator() -> Coordinator { Coordinator() }
  func makeNSView(context: Context) -> AVPlayerView {
    let view = AVPlayerView()
    view.player = player
    view.controlsStyle = .none
    view.videoGravity = .resizeAspect
    context.coordinator.observation = view.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak player] view, _ in
      guard let player, view.isReadyForDisplay, view.player === player else { return }
      Task { @MainActor in onReady?(player) }
    }
    if #available(macOS 26.0, *) { view.preferredDisplayDynamicRange = range.avDisplayRange }
    return view
  }
  func updateNSView(_ view: AVPlayerView, context: Context) {
    if view.player !== player { view.player = player }
    if #available(macOS 26.0, *), view.preferredDisplayDynamicRange != range.avDisplayRange {
      view.preferredDisplayDynamicRange = range.avDisplayRange
    }
  }
}

struct PlayerScreen: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @ObservedObject var model: AppModel
  var nativeOverlay = false
  let symbols = [
    "gobackward.10", "pause.fill", "goforward.10", "waveform", "captions.bubble", "xmark", "slider.horizontal.3", "forward.end.fill", "speedometer", "speaker.wave.2", "backward.end.fill", "tv", "list.bullet.rectangle",
  ]
  let labels = ["后退", "播放/暂停", "前进", "音轨", "字幕", "退出播放", "画面", "下一个", "倍速", "音量", "上一个", "清晰度", "选集"].map { LT($0) }
  var body: some View {
    ZStack(alignment: .bottom) {
      if nativeOverlay { Color.clear.ignoresSafeArea() } else { Color.black.ignoresSafeArea() }
      if let player = model.player {
        NativePlayer(player: player, range: model.videoPresentation.preference,
          onReady: { [weak model] player in model?.benchmarkDisplayReady(player) })
          .id(ObjectIdentifier(player)).ignoresSafeArea()
      }
      if let engine = model.vlcEngine { VLCVideoSurface(engine: engine).ignoresSafeArea() }
      if let backdrop = model.documentationPlayerBackdrop {
        Artwork(address: backdrop).ignoresSafeArea()
      }
      VStack(alignment: .leading, spacing: 10) {
        VStack(alignment: .leading, spacing: 4) {
          Text(model.playbackTitle)
            .font(.system(size: 28, weight: .bold))
            .tracking(-0.4)
            .lineLimit(1)
            .shadow(color: .black.opacity(0.55), radius: 10, y: 2)
          if let item = model.playingItem {
            let active = model.playerControlsVisible && model.playbackInterruption == nil
            if item.source == "mtv.bilibili", !item.subtitle.isEmpty {
              HStack(spacing: 7) {
                Text(item.subtitle).font(.system(size: 14, weight: .medium)).foregroundStyle(.white.opacity(0.78)).lineLimit(1).frame(maxWidth: 220, alignment: .leading)
                if !item.overview.isEmpty {
                  Text("·").foregroundStyle(.white.opacity(0.55))
                  PlaybackMarquee(text: item.overview, active: active)
                }
              }
            } else {
              let summary = [item.subtitle, item.overview].filter { !$0.isEmpty }.joined(separator: " · ")
              if !summary.isEmpty { PlaybackMarquee(text: summary, active: active).foregroundStyle(.white.opacity(0.78)) }
            }
          }
          if let message = model.mpvEngine?.subtitleError {
            Text(message).font(.system(size: 14)).foregroundStyle(.white.opacity(0.72))
          }
        }
        .padding(.horizontal, 6)

        VStack(spacing: 14) {
          if model.isLiveBroadcastPlayback {
            HStack(spacing: 8) {
              Circle().fill(Color.red).frame(width: 8, height: 8)
              Text(L("直播")).font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
              Spacer()
            }.padding(.horizontal, 6)
          } else {
            PlayerTimeline(model: model).id(model.playingItem?.id)
          }
          HStack(spacing: 4) {
            ForEach(model.playerControlIndices.filter { [10, 0, 1, 2, 7].contains($0) }, id: \.self) { index in
              transportControl(index)
            }
            Capsule()
              .fill(.white.opacity(0.16))
              .frame(width: 1, height: 18)
              .padding(.horizontal, 6)
            ForEach(model.playerControlIndices.filter { ![10, 0, 1, 2, 7].contains($0) }, id: \.self) { index in
              utilityControl(index)
            }
          }
          .padding(.horizontal, 7)
          .padding(.vertical, 6)
          .background {
            Capsule()
              .fill(Color.black.opacity(0.34))
              .tvGlass(radius: 999)
              .overlay(
                Capsule().strokeBorder(
                  LinearGradient(
                    colors: [.white.opacity(0.20), .white.opacity(0.06), .white.opacity(0.02)],
                    startPoint: .top, endPoint: .bottom
                  ),
                  lineWidth: 0.75
                )
              )
              .shadow(color: .black.opacity(0.32), radius: 22, y: 8)
          }
          .frame(maxWidth: .infinity, alignment: .center)
        }
      }
      .padding(.horizontal, 40).padding(.bottom, 26).padding(.top, 64)
      .background(
        LinearGradient(
          stops: [
            .init(color: .clear, location: 0),
            .init(color: .black.opacity(0.20), location: 0.44),
            .init(color: .black.opacity(0.66), location: 1),
          ],
          startPoint: .top, endPoint: .bottom
        )
      )
      .opacity(model.playerControlsVisible && model.playbackInterruption == nil && !model.playbackCompleted ? 1 : 0)
      .allowsHitTesting(model.playerControlsVisible && model.playbackInterruption == nil && !model.playbackCompleted)
      .animation(
        reduceMotion ? nil : .easeInOut(duration: 0.25), value: model.playerControlsVisible)
      VStack(alignment: .trailing, spacing: 10) {
        if model.playerVolumeHUDVisible, !model.playbackVolumeVisible {
          let pct = Int((model.playbackVolume * 100).rounded())
          let boosted = model.playbackVolume > 1.001
          HStack(spacing: 10) {
            Image(systemName: model.playbackVolume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill")
              .font(.system(size: 15, weight: .semibold))
              .foregroundStyle(boosted ? .orange : .white)
            ZStack(alignment: .leading) {
              Capsule().fill(.white.opacity(0.24)).frame(width: 88, height: 4.5)
              Capsule().fill(boosted ? Color.orange : Color.white)
                .frame(width: 88 * CGFloat(min(1, max(0, model.playbackVolume / PlaybackVolumeControl.maxVolume))), height: 4.5)
            }
            Text("\(pct)%").font(.system(size: 14, weight: .semibold, design: .rounded)).monospacedDigit()
              .foregroundStyle(boosted ? .orange : .white)
              .frame(minWidth: 42, alignment: .trailing)
          }
          .padding(.horizontal, 16).padding(.vertical, 10)
          .background {
            Capsule()
              .fill(Color.black.opacity(0.36))
              .tvGlass(radius: 999)
              .overlay(
                Capsule().strokeBorder(
                  LinearGradient(colors: [.white.opacity(0.20), .white.opacity(0.05)], startPoint: .top, endPoint: .bottom),
                  lineWidth: 0.75
                )
              )
              .shadow(color: .black.opacity(0.26), radius: 16, y: 6)
          }
        }
        if let seekText = model.playerSeekHUD, !model.playerControlsVisible {
          Text(seekText)
            .font(.system(size: 16, weight: .semibold, design: .rounded)).monospacedDigit()
            .foregroundStyle(.white)
            .padding(.horizontal, 16).padding(.vertical, 9)
            .background {
              Capsule()
                .fill(Color.black.opacity(0.36))
                .tvGlass(radius: 999)
                .overlay(
                  Capsule().strokeBorder(
                    LinearGradient(colors: [.white.opacity(0.20), .white.opacity(0.05)], startPoint: .top, endPoint: .bottom),
                    lineWidth: 0.75
                  )
                )
                .shadow(color: .black.opacity(0.26), radius: 16, y: 6)
            }
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
      .padding(.top, 26).padding(.trailing, 40)
      .allowsHitTesting(false)
      if let message = model.playbackInterruption {
        TVPopupBackdrop()
        VStack(spacing: 24) {
          Image(systemName: "play.slash").font(.system(size: 38, weight: .light))
          Text(model.playbackInterruptionTitle).font(.system(size: 32, weight: .semibold))
          Text(message).font(.system(size: 20)).foregroundStyle(.secondary)
            .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
          HStack(spacing: 20) {
            ForEach(0..<2) { index in
              TVButton(selected: model.playbackInterruptionButton == index,
                action: { model.playbackInterruptionCommand(index) },
                hover: { model.playbackInterruptionButton = index }) {
                Text(index == 0 ? L("重新播放") : L("返回")).font(.system(size: 20, weight: .semibold))
                  .frame(width: 180, height: 64)
              }
            }
          }
        }.padding(44).frame(width: 620).tvPopupSurface(radius: 30)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }.onContinuousHover { phase in
      if case .active = phase, TVPointerFocus.acceptsHover { model.showPlayerControls() }
    }
  }
  private func transportControl(_ index: Int) -> some View {
    let enabled = index == 7 ? model.canStepVideo(1) : index == 10 ? model.canStepVideo(-1) : true
    let selected = !model.playerTimelineFocused && model.playerButton == index
    let isPlayPause = index == 1
    return Button {
      model.cancelPlayerScrub(); model.playerButton = index; model.playerCommand(index)
    } label: {
      Image(systemName: isPlayPause && model.paused ? "play.fill" : symbols[index])
        .font(.system(size: isPlayPause ? 21 : (index == 0 || index == 2 ? 18 : 15), weight: .semibold))
        .foregroundStyle(selected ? Color.black.opacity(0.92) : Color.white.opacity(0.86))
        .frame(width: isPlayPause ? 60 : 44, height: 40)
        .background(selected ? Color.white.opacity(0.95) : Color.clear, in: Capsule())
        .shadow(color: .black.opacity(selected ? 0.22 : 0), radius: 10, y: 3)
        .contentShape(Capsule())
    }
    .buttonStyle(.plain).focusable(false)
    .accessibilityLabel(labels[index])
    .scaleEffect(selected && !reduceMotion ? 1.04 : 1)
    .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.84), value: selected)
    .tvPointerFocus {
      model.cancelPlayerScrub(); model.playerButton = index; model.showPlayerControls()
    }
    .disabled(!enabled).opacity(enabled ? 1 : 0.30)
  }
  private func utilityControl(_ index: Int) -> some View {
    let selected = !model.playerTimelineFocused && model.playerButton == index
    let text = index == 8 ? String(format: "%g×", model.playbackRate) : index == 11 ? model.bilibiliActualQualityTitle : (index == 12 && model.isLiveBroadcastPlayback ? L("频道") : labels[index])
    return Button {
      model.cancelPlayerScrub(); model.playerButton = index; model.playerCommand(index)
    } label: {
      HStack(spacing: 5) {
        if index != 8 {
          Image(systemName: symbols[index])
            .font(.system(size: 13, weight: .semibold))
        }
        Text(text)
          .font(.system(size: 14, weight: .semibold))
          .monospacedDigit()
          .lineLimit(1)
      }
      .foregroundStyle(selected ? Color.black.opacity(0.92) : Color.white.opacity(0.86))
      .padding(.horizontal, 14)
      .frame(height: 40)
      .background(selected ? Color.white.opacity(0.95) : Color.clear, in: Capsule())
      .shadow(color: .black.opacity(selected ? 0.22 : 0), radius: 10, y: 3)
      .contentShape(Capsule())
    }
    .buttonStyle(.plain).focusable(false)
    .accessibilityLabel(labels[index])
    .scaleEffect(selected && !reduceMotion ? 1.04 : 1)
    .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.84), value: selected)
    .tvPointerFocus {
      model.cancelPlayerScrub(); model.playerButton = index; model.showPlayerControls()
    }
  }
  func clock(_ value: Double) -> String {
    guard value.isFinite else { return "--:--" }
    return String(format: "%02d:%02d", Int(max(0, value)) / 60, Int(max(0, value)) % 60)
  }
}
