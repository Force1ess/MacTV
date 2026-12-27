import AppKit
import AVFoundation
import ImageIO
import MTVCore
import Photos
import PhotosUI
import SwiftUI

@MainActor final class NativeMediaController: ObservableObject {
  enum ViewerMode: Equatable {
    case stillImage
    case livePhoto
    case video
    case audio
  }

  @Published private(set) var item: MediaItem?
  @Published private(set) var mode: ViewerMode = .stillImage
  @Published private(set) var image: NSImage?
  @Published private(set) var livePhoto: PHLivePhoto?
  @Published private(set) var livePhotoReplayNonce: Int = 0
  @Published private(set) var livePhotoPlaying = false
  @Published private(set) var videoPlayer: AVPlayer?
  @Published private(set) var audioArtwork: NSImage?
  @Published private(set) var lyrics: [LyricLine] = []
  @Published var queuePositionLabel: String = ""
  @Published private(set) var message = ""
  @Published private(set) var icloudProgress: Double?
  @Published private(set) var details: ApplePhotosLibrary.AssetDetails?
  @Published private(set) var itemPosition: (index: Int, total: Int)?
  @Published private(set) var slideshowActive = false
  @Published private(set) var hudVisible = true
  @Published private(set) var paused = false
  @Published private(set) var audioState = "idle"
  @Published private(set) var volume: Float = 1
  var systemVolumeScale: Float = 1 {
    didSet {
      player?.volume = volume * systemVolumeScale
      videoPlayer?.volume = volume * systemVolumeScale
    }
  }
  private var volumeBeforeMute: Float = 1
  private var audioObservation: NSKeyValueObservation?
  private var audioStatusObservation: NSKeyValueObservation?
  private var endedObserver: NSObjectProtocol?
  @Published private(set) var elapsed: Double = 0
  @Published private(set) var duration: Double = 0
  @Published private(set) var imageFailure: [String: String] = [:]
  private var player: AVPlayer?
  private var observer: Any?
  private var loading: Task<Void, Never>?
  private var detailsTask: Task<Void, Never>?
  private var slideshowTask: Task<Void, Never>?
  private var hudHideTask: Task<Void, Never>?
  private var appleMusicPollTask: Task<Void, Never>?
  private var isAppleMusic = false
  private var generation = UUID()
  var onStep: ((Int) -> Void)?
  var isPresented: Bool { item != nil }

  // MARK: - Apple Photos (Still / Live Photo / Video)

  func openApplePhoto(_ item: MediaItem, index: Int, total: Int) {
    let keepSlideshow = slideshowActive
    close()
    self.item = item
    self.itemPosition = total > 0 ? (index, total) : nil
    self.hudVisible = true
    let attempt = generation
    let reference = item.reference ?? ""
    let parsed = ApplePhotosLibrary.AssetKind.parse(reference)

    // Load EXIF / asset details in background
    detailsTask = Task {
      let meta = await ApplePhotosLibrary.shared.assetDetails(reference: reference)
      guard !Task.isCancelled, generation == attempt else { return }
      self.details = meta
    }

    switch parsed {
    case .livePhoto:
      mode = .livePhoto
      loading = Task {
        // Show crisp still immediately while PHLivePhoto resolves
        if let stillData = try? await ApplePhotosLibrary.shared.read(reference: reference),
           let decoded = await Self.decodeImage(stillData),
           !Task.isCancelled, generation == attempt {
          self.image = NSImage(cgImage: decoded, size: NSSize(width: decoded.width, height: decoded.height))
        }
        do {
          let lp = try await ApplePhotosLibrary.shared.requestLivePhoto(
            reference: reference,
            targetSize: CGSize(width: 2560, height: 2560)
          ) { pct in
            Task { @MainActor in
              guard self.generation == attempt else { return }
              self.icloudProgress = pct < 0.99 ? pct : nil
            }
          }
          guard !Task.isCancelled, generation == attempt else { return }
          self.icloudProgress = nil
          self.livePhoto = lp
          self.livePhotoReplayNonce += 1
          self.scheduleHUDHide(after: 3.5)
        } catch {
          guard !Task.isCancelled, generation == attempt else { return }
          self.icloudProgress = nil
          if self.image == nil {
            self.message = error.localizedDescription
          }
        }
      }
      if keepSlideshow { startSlideshow() }

    case .video:
      mode = .video
      audioState = "loading"
      loading = Task {
        do {
          let playerItem = try await ApplePhotosLibrary.shared.requestVideoPlayerItem(reference: reference) { pct in
            Task { @MainActor in
              guard self.generation == attempt else { return }
              self.icloudProgress = pct < 0.99 ? pct : nil
            }
          }
          guard !Task.isCancelled, generation == attempt else { return }
          self.icloudProgress = nil
          let avPlayer = AVPlayer(playerItem: playerItem)
          if let output = try? AudioOutputHardware.resolve()?.uid {
            avPlayer.audioOutputDeviceUniqueID = output
          }
          avPlayer.volume = volume * systemVolumeScale
          self.player = avPlayer
          self.videoPlayer = avPlayer
          self.attachPlayerObservers(avPlayer, attempt: attempt, isVideo: true)
          avPlayer.play()
          self.scheduleHUDHide(after: 3.5)
        } catch {
          guard !Task.isCancelled, generation == attempt else { return }
          self.icloudProgress = nil
          self.audioState = "failed"
          self.message = error.localizedDescription
        }
      }

    default:
      mode = .stillImage
      loading = Task {
        do {
          let data = try await ApplePhotosLibrary.shared.read(reference: reference) { pct in
            Task { @MainActor in
              guard self.generation == attempt else { return }
              self.icloudProgress = pct < 0.99 ? pct : nil
            }
          }
          let decoded = await Self.decodeImage(data)
          guard !Task.isCancelled, generation == attempt else { return }
          self.icloudProgress = nil
          guard let decoded else {
            imageFailure = ["stage": "decode"]
            message = L("This image could not be opened.")
            return
          }
          image = NSImage(cgImage: decoded, size: NSSize(width: decoded.width, height: decoded.height))
          self.scheduleHUDHide(after: 3.5)
        } catch {
          guard !Task.isCancelled, generation == attempt else { return }
          self.icloudProgress = nil
          let value = error as NSError
          imageFailure = ["stage": "download", "domain": value.domain, "code": String(value.code)]
          message = error.localizedDescription
        }
      }
      if keepSlideshow { startSlideshow() }
    }
  }

  // MARK: - Remote Photo (Quark / Generic)

  func openRemote(_ item: MediaItem, read: @escaping @Sendable () async throws -> Data, failure: @escaping @MainActor (Error) -> Void) {
    close(); self.item = item; self.mode = .stillImage; let attempt = generation
    loading = Task {
      do {
        let data = try await read()
        let decoded = await Self.decodeImage(data)
        guard !Task.isCancelled, generation == attempt else { return }
        guard let decoded else { imageFailure = ["stage":"decode"]; message = L("This image could not be opened."); return }
        image = NSImage(cgImage:decoded,size:NSSize(width:decoded.width,height:decoded.height))
        self.scheduleHUDHide(after: 3.5)
      } catch {
        guard !Task.isCancelled, generation == attempt else { return }
        let value = error as NSError
        imageFailure = ["stage":"download","domain":value.domain,"code":String(value.code)]
        message = L("This image could not be opened.")
        failure(error)
      }
    }
  }

  // MARK: - Apple Music Bridge

  func openAppleMusic(_ item: MediaItem) {
    close()
    self.item = item
    self.mode = .audio
    isAppleMusic = true
    audioState = "loading"
    let attempt = generation
    if let artRef = item.artworkReference ?? item.reference {
      loading = Task {
        guard let data = try? await MusicArtwork.shared.data(owner: item.source, track: artRef),
              !Task.isCancelled, generation == attempt,
              let cg = await Self.decodeImage(data, maxPixel: 1024) else { return }
        audioArtwork = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
      }
    }
    let ref = item.reference ?? ""
    appleMusicPollTask = Task {
      do {
        try await AppleMusicBridge.shared.play(reference: ref)
      } catch {
        guard !Task.isCancelled, generation == attempt else { return }
        audioState = "failed"
        message = error.localizedDescription
        return
      }
      var sawPlaying = false
      while !Task.isCancelled && generation == attempt {
        if let st = await AppleMusicBridge.shared.status() {
          guard !Task.isCancelled, generation == attempt else { break }
          audioState = st.state
          paused = st.state != "playing"
          elapsed = st.position.isFinite ? st.position : 0
          duration = st.duration.isFinite ? st.duration : 0
          volume = Float(st.volume) / 100.0
          if st.state == "playing" { sawPlaying = true }
          if sawPlaying && st.state == "stopped" && duration > 0 && elapsed == 0 {
            audioState = "ended"
            paused = true
            onStep?(1)
            break
          }
        }
        try? await Task.sleep(for: .milliseconds(900))
      }
    }
  }

  // MARK: - Local File Photo / Audio

  func open(_ item: MediaItem, url: URL, access: ScopedFileAccess) {
    close(); self.item = item; let attempt = generation
    if item.kind == .photo {
      mode = .stillImage
      loading = Task {
        let decoded = await Task.detached(priority:.userInitiated) { () -> (CGImage?, [String:String]) in
          do {
            let data = try ScopedFileReader.read(url,access:access,maximumBytes:15_000_000)
            guard let source = CGImageSourceCreateWithData(data as CFData,nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source,0,[kCGImageSourceCreateThumbnailFromImageAlways:true,
                kCGImageSourceCreateThumbnailWithTransform:true,kCGImageSourceThumbnailMaxPixelSize:4096] as CFDictionary) else { return (nil,["stage":"decode"]) }
            return (image,[:])
          } catch {
            let error = error as NSError
            var details = ["stage":"read", "domain":error.domain, "code":String(error.code)]
            if case .within(let root) = access, let canonical = try? ScopedFileReader.canonicalPath(url) {
              details["canonicalPathWithinRoot"] = String(canonical.hasPrefix(root.path + "/"))
            }
            return (nil,details)
          }
        }.value
        guard !Task.isCancelled, generation == attempt else { return }
        imageFailure = decoded.1
        if let decoded = decoded.0 {
          image = NSImage(cgImage:decoded,size:NSSize(width:decoded.width,height:decoded.height))
          self.scheduleHUDHide(after: 3.5)
        } else { message = L("This image could not be opened.") }
      }
    } else {
      mode = .audio
      let player = AVPlayer(url:url); self.player = player; audioState = "loading"
      do { player.audioOutputDeviceUniqueID = try AudioOutputHardware.resolve()?.uid }
      catch { message = error.localizedDescription; audioState = "failed"; return }
      player.volume = volume * systemVolumeScale
      if let track = item.reference {
        loading = Task {
          guard let data = try? await MusicArtwork.shared.data(owner:item.source,track:track), !Task.isCancelled,
            let cg = await Self.decodeImage(data, maxPixel: 1024) else { return }
          guard generation == attempt else { return }
          audioArtwork = NSImage(cgImage:cg,size:NSSize(width:cg.width,height:cg.height))
        }
      }
      attachPlayerObservers(player, attempt: attempt, isVideo: false)
      player.play()
    }
  }

  func openRemoteAudio(_ item: MediaItem, url: URL, headers: [String: String] = [:], artworkURL: URL? = nil, lyrics: [LyricLine] = [], queueLabel: String = "") {
    close()
    self.item = item
    self.lyrics = lyrics
    self.queuePositionLabel = queueLabel
    let attempt = generation
    mode = .audio
    let asset = AVURLAsset(url: url, options: headers.isEmpty ? nil : ["AVURLAssetHTTPHeaderFieldsKey": headers])
    let player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
    self.player = player
    audioState = "loading"
    do { player.audioOutputDeviceUniqueID = try AudioOutputHardware.resolve()?.uid }
    catch { message = error.localizedDescription; audioState = "failed"; return }
    player.volume = volume * systemVolumeScale
    if let artworkURL {
      loading = Task {
        guard let (data, _) = try? await SystemProxyResolver.directSession(timeout: 8).data(from: artworkURL),
              !Task.isCancelled,
              let cg = await Self.decodeImage(data, maxPixel: 1024) else { return }
        guard generation == attempt else { return }
        audioArtwork = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
      }
    }
    attachPlayerObservers(player, attempt: attempt, isVideo: false)
    player.play()
  }

  private func attachPlayerObservers(_ player: AVPlayer, attempt: UUID, isVideo: Bool) {
    audioStatusObservation = player.observe(\.currentItem?.status, options: [.initial, .new]) { [weak self, weak player] _, _ in
      Task { @MainActor in
        guard let self, let player, self.player === player, self.generation == attempt else { return }
        if player.currentItem?.status == .failed {
          self.audioState = "failed"
          self.message = player.currentItem?.error?.localizedDescription ?? (isVideo ? L("无法播放此视频。") : L("This audio file could not be played."))
        }
      }
    }
    endedObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: player.currentItem, queue: .main) { [weak self, weak player] _ in
      Task { @MainActor in
        guard let self, let player, self.player === player, self.generation == attempt else { return }
        self.audioState = "ended"; self.paused = true
        if !isVideo { self.onStep?(1) }
        else { self.hudVisible = true }
      }
    }
    audioObservation = player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self, weak player] _, _ in
      Task { @MainActor in
        guard let self, let player, self.player === player, self.generation == attempt else { return }
        guard player.currentItem?.status != .failed, self.audioState != "ended" else { return }
        self.audioState = player.timeControlStatus == .playing ? "playing" : player.timeControlStatus == .waitingToPlayAtSpecifiedRate ? "buffering" : "paused"
        self.paused = player.timeControlStatus != .playing
      }
    }
    observer = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.35, preferredTimescale: 600), queue: .main) { [weak self, weak player] time in
      Task { @MainActor in
        guard let self, self.player === player, self.generation == attempt else { return }
        self.elapsed = time.seconds.isFinite ? time.seconds : 0
        if let value = player?.currentItem?.duration.seconds, value.isFinite { self.duration = value }
      }
    }
  }

  // MARK: - Remote-Native Input Handling

  func handle(_ action: InputAction) {
    switch action {
    case .back, .home, .menu:
      close()
    case .left:
      switch mode {
      case .stillImage, .livePhoto:
        stopSlideshow()
        onStep?(-1)
      case .video:
        revealHUDTemporarily()
        seek(-10)
      case .audio:
        seek(-15)
      }
    case .right:
      switch mode {
      case .stillImage, .livePhoto:
        stopSlideshow()
        onStep?(1)
      case .video:
        revealHUDTemporarily()
        seek(10)
      case .audio:
        seek(15)
      }
    case .up:
      switch mode {
      case .stillImage, .livePhoto:
        hudVisible.toggle()
        hudHideTask?.cancel()
      case .video, .audio:
        onStep?(-1)
      }
    case .down:
      switch mode {
      case .stillImage, .livePhoto:
        hudVisible.toggle()
        hudHideTask?.cancel()
      case .video, .audio:
        onStep?(1)
      }
    case .select:
      switch mode {
      case .livePhoto:
        revealHUDTemporarily()
        if livePhoto != nil {
          livePhotoReplayNonce += 1
        }
      case .stillImage:
        if slideshowActive {
          stopSlideshow()
          revealHUDTemporarily()
        } else {
          startSlideshow()
          revealHUDTemporarily()
        }
      case .video:
        revealHUDTemporarily()
        if let player {
          if audioState == "ended" {
            player.seek(to: .zero)
            player.play()
            paused = false
          } else {
            paused.toggle()
            if paused { player.pause() } else { player.play() }
          }
        }
      case .audio:
        if isAppleMusic {
          paused.toggle()
          audioState = paused ? "paused" : "playing"
          Task { await AppleMusicBridge.shared.togglePlayPause() }
        } else if let player {
          paused.toggle(); if paused { player.pause() } else { player.play() }
        }
      }
    default: break
    }
  }

  func setLivePhotoPlaying(_ playing: Bool) {
    livePhotoPlaying = playing
  }

  private func startSlideshow() {
    slideshowTask?.cancel()
    slideshowActive = true
    let attempt = generation
    slideshowTask = Task {
      while !Task.isCancelled && generation == attempt && slideshowActive {
        try? await Task.sleep(for: .milliseconds(4500))
        guard !Task.isCancelled && generation == attempt && slideshowActive else { break }
        onStep?(1)
        break
      }
    }
  }

  private func stopSlideshow() {
    slideshowActive = false
    slideshowTask?.cancel()
    slideshowTask = nil
  }

  private func revealHUDTemporarily() {
    hudVisible = true
    scheduleHUDHide(after: 3.5)
  }

  private func scheduleHUDHide(after seconds: Double) {
    hudHideTask?.cancel()
    let attempt = generation
    hudHideTask = Task {
      try? await Task.sleep(for: .milliseconds(Int(seconds * 1000)))
      guard !Task.isCancelled, generation == attempt, !paused || mode != .video else { return }
      hudVisible = false
    }
  }

  func seekTo(_ seconds: Double) -> Bool {
    guard let player, seconds.isFinite, seconds >= 0, duration > 0, seconds < duration else { return false }
    player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600)); return true
  }

  func setOutput(_ output: AudioOutputDevice?) {
    player?.audioOutputDeviceUniqueID = output?.uid
    videoPlayer?.audioOutputDeviceUniqueID = output?.uid
  }

  func volumeKey(_ key: Int) {
    if key == 7 {
      if volume > 0 { volumeBeforeMute = volume; volume = 0 } else { volume = max(0.05, volumeBeforeMute) }
    } else { volume = min(1, max(0, volume + (key == 0 ? 0.0625 : -0.0625))) }
    if isAppleMusic {
      let pct = Int(round(volume * 100))
      Task { await AppleMusicBridge.shared.setVolume(pct) }
    } else {
      player?.volume = volume * systemVolumeScale
      videoPlayer?.volume = volume * systemVolumeScale
    }
    if mode == .video { revealHUDTemporarily() }
  }

  private func seek(_ offset: Double) {
    if isAppleMusic {
      guard duration > 0 else { return }
      let target = min(max(0, elapsed + offset), duration)
      elapsed = target
      Task { await AppleMusicBridge.shared.seek(to: target) }
      return
    }
    guard let player, duration > 0 else { return }
    let target = min(max(0, elapsed + offset), duration)
    elapsed = target
    player.seek(to: CMTime(seconds: target, preferredTimescale: 600))
  }

  func close() {
    let wasAppleMusic = isAppleMusic
    generation = UUID()
    loading?.cancel(); loading = nil
    detailsTask?.cancel(); detailsTask = nil
    slideshowTask?.cancel(); slideshowTask = nil
    hudHideTask?.cancel(); hudHideTask = nil
    appleMusicPollTask?.cancel(); appleMusicPollTask = nil
    isAppleMusic = false
    if wasAppleMusic { Task { await AppleMusicBridge.shared.pause() } }
    if let observer, let player { player.removeTimeObserver(observer) }
    if let endedObserver { NotificationCenter.default.removeObserver(endedObserver) }; endedObserver = nil
    audioStatusObservation = nil; audioArtwork = nil; lyrics = []
    observer = nil; audioObservation = nil
    player?.pause(); player = nil
    videoPlayer = nil
    item = nil
    image = nil
    livePhoto = nil
    livePhotoPlaying = false
    details = nil
    itemPosition = nil
    icloudProgress = nil
    slideshowActive = false
    hudVisible = true
    mode = .stillImage
    audioState = "idle"
    elapsed = 0; duration = 0; paused = false; message = ""; imageFailure = [:]
  }

  private nonisolated static func decodeImage(_ data: Data, maxPixel: Int = 4096) async -> CGImage? {
    await Task.detached(priority: .userInitiated) {
      guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
      return CGImageSourceCreateThumbnailAtIndex(source, 0, [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: maxPixel
      ] as CFDictionary)
    }.value
  }
}

// MARK: - AppKit Bridges for Live Photo & Native Video

private struct LivePhotoPlayerRepresentable: NSViewRepresentable {
  let livePhoto: PHLivePhoto
  let replayNonce: Int
  let onPlaybackChange: (Bool) -> Void

  final class Coordinator: NSObject, PHLivePhotoViewDelegate {
    var lastNonce = -1
    var lastPhotoID: ObjectIdentifier?
    let onPlaybackChange: (Bool) -> Void
    init(onPlaybackChange: @escaping (Bool) -> Void) { self.onPlaybackChange = onPlaybackChange }
    func livePhotoView(_ livePhotoView: PHLivePhotoView, willBeginPlaybackWith playbackStyle: PHLivePhotoViewPlaybackStyle) {
      Task { @MainActor in onPlaybackChange(true) }
    }
    func livePhotoView(_ livePhotoView: PHLivePhotoView, didEndPlaybackWith playbackStyle: PHLivePhotoViewPlaybackStyle) {
      Task { @MainActor in onPlaybackChange(false) }
    }
  }

  func makeCoordinator() -> Coordinator { Coordinator(onPlaybackChange: onPlaybackChange) }

  func makeNSView(context: Context) -> PHLivePhotoView {
    let view = PHLivePhotoView()
    view.contentMode = .aspectFit
    view.isMuted = false
    view.delegate = context.coordinator
    view.livePhoto = livePhoto
    return view
  }

  func updateNSView(_ view: PHLivePhotoView, context: Context) {
    let id = ObjectIdentifier(livePhoto)
    if context.coordinator.lastPhotoID != id {
      context.coordinator.lastPhotoID = id
      view.livePhoto = livePhoto
    }
    if context.coordinator.lastNonce != replayNonce {
      context.coordinator.lastNonce = replayNonce
      view.stopPlayback()
      view.startPlayback(with: .full)
    }
  }
}

private struct NativeVideoLayerView: NSViewRepresentable {
  let player: AVPlayer

  final class PlayerHostView: NSView {
    let playerLayer = AVPlayerLayer()
    override init(frame: NSRect) {
      super.init(frame: frame)
      wantsLayer = true
      layer?.backgroundColor = NSColor.black.cgColor
      playerLayer.videoGravity = .resizeAspect
      layer?.addSublayer(playerLayer)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
      super.layout()
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      playerLayer.frame = bounds
      CATransaction.commit()
    }
  }

  func makeNSView(context: Context) -> PlayerHostView {
    let view = PlayerHostView()
    view.playerLayer.player = player
    return view
  }

  func updateNSView(_ view: PlayerHostView, context: Context) {
    if view.playerLayer.player !== player {
      view.playerLayer.player = player
    }
  }
}

// MARK: - Fullscreen Native Media Panel (100% Remote-Native, Zero Mouse-Only Close Buttons)

struct NativeMediaPanel: View {
  @ObservedObject var controller: NativeMediaController

  private func timeLabel(_ seconds: Double) -> String {
    guard seconds.isFinite && seconds >= 0 else { return "0:00" }
    return ApplePhotosLibrary.formatDuration(Int(seconds))
  }

  var body: some View {
    ZStack {
      Color.black.ignoresSafeArea()

      // Main Media Surface
      switch controller.mode {
      case .stillImage:
        if let image = controller.image {
          Image(nsImage: image)
            .resizable()
            .scaledToFit()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea()
        } else if controller.message.isEmpty {
          ProgressView().controlSize(.large).tint(.white)
        }

      case .livePhoto:
        ZStack {
          if let image = controller.image {
            Image(nsImage: image)
              .resizable()
              .scaledToFit()
              .frame(maxWidth: .infinity, maxHeight: .infinity)
              .ignoresSafeArea()
          }
          if let livePhoto = controller.livePhoto {
            LivePhotoPlayerRepresentable(
              livePhoto: livePhoto,
              replayNonce: controller.livePhotoReplayNonce,
              onPlaybackChange: { controller.setLivePhotoPlaying($0) }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea()
          } else if controller.image == nil && controller.message.isEmpty {
            ProgressView().controlSize(.large).tint(.white)
          }
        }

      case .video:
        if let player = controller.videoPlayer {
          NativeVideoLayerView(player: player)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea()
        } else if controller.message.isEmpty {
          VStack(spacing: 16) {
            ProgressView().controlSize(.large).tint(.white)
            if let pct = controller.icloudProgress {
              Text("正在从 iCloud 加载视频 \(Int(pct * 100))%").font(.system(size: 17)).foregroundStyle(.white.opacity(0.8))
            }
          }
        }

      case .audio:
        ZStack {
          if let image = controller.audioArtwork {
            Image(nsImage: image).resizable().scaledToFill()
              .blur(radius: 72)
              .opacity(0.22)
              .ignoresSafeArea()
            Color.black.opacity(0.45).ignoresSafeArea()
          }
          VStack(spacing: 24) {
            if let image = controller.audioArtwork {
              Image(nsImage: image).resizable().scaledToFit().frame(width: 280, height: 280)
                .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                .shadow(color: .black.opacity(0.65), radius: 28, y: 14)
            } else {
              Image(systemName: "music.note").font(.system(size: 100)).foregroundStyle(.white.opacity(0.75))
            }
            Text(controller.item?.title ?? "").font(.system(size: 40, weight: .bold))
            Text(controller.item?.subtitle ?? "").font(.title2).foregroundStyle(.secondary)
          if !controller.lyrics.isEmpty {
            let activeIdx = NetEaseMusicCatalog.activeLyricIndex(in: controller.lyrics, at: controller.elapsed) ?? 0
            VStack(spacing: 8) {
              if activeIdx > 0 {
                Text(controller.lyrics[activeIdx - 1].text)
                  .font(.system(size: 16, weight: .regular))
                  .foregroundStyle(.white.opacity(0.40))
                  .lineLimit(1)
              }
              Text(controller.lyrics[activeIdx].text)
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(2)
                .multilineTextAlignment(.center)
              if activeIdx + 1 < controller.lyrics.count {
                Text(controller.lyrics[activeIdx + 1].text)
                  .font(.system(size: 16, weight: .regular))
                  .foregroundStyle(.white.opacity(0.46))
                  .lineLimit(1)
              }
            }
            .frame(maxWidth: 760, minHeight: 74)
          }
          if controller.duration > 0 {
            VStack(spacing: 8) {
              ProgressView(value: min(controller.elapsed, controller.duration), total: max(1, controller.duration))
                .frame(width: 620)
              HStack {
                Text(timeLabel(controller.elapsed))
                Spacer()
                Text(timeLabel(controller.duration))
              }.font(.system(size: 14).monospacedDigit()).foregroundStyle(.secondary).frame(width: 620)
            }
          }
            HStack(spacing: 20) {
              Label(
                controller.audioState == "playing" ? L("正在播放") :
                  controller.audioState == "paused" ? L("已暂停") :
                  controller.audioState == "buffering" || controller.audioState == "loading" ? L("缓冲中") :
                  LT(controller.audioState.capitalized),
                systemImage: controller.paused ? "pause.fill" : "play.fill"
              ).foregroundStyle(.secondary)
              if !controller.queuePositionLabel.isEmpty {
                Text(controller.queuePositionLabel).foregroundStyle(.secondary).monospacedDigit()
              }
              Label("\(Int(controller.volume * 100))%", systemImage: controller.volume == 0 ? "speaker.slash" : "speaker.wave.2")
                .foregroundStyle(.secondary)
            }
            Text(L("← → 快进/快退 15 秒   ·   ↑ ↓ 切歌   ·   确认 播放/暂停")).font(.system(size: 15)).foregroundStyle(.secondary)
          }
        }
      }

      // Top-left Live Photo / Slideshow status pill
      if controller.mode == .livePhoto || controller.slideshowActive {
        VStack {
          HStack(spacing: 10) {
            if controller.mode == .livePhoto {
              HStack(spacing: 6) {
                Image(systemName: "livephoto")
                  .symbolEffect(.pulse, isActive: controller.livePhotoPlaying)
                Text(controller.livePhotoPlaying ? "实况播放中" : "实况")
              }
              .font(.system(size: 14, weight: .semibold))
              .padding(.horizontal, 14).padding(.vertical, 8)
              .background(.ultraThinMaterial, in: Capsule())
              .environment(\.colorScheme, .dark)
            }
            if controller.slideshowActive {
              HStack(spacing: 6) {
                Image(systemName: "play.rectangle.fill")
                Text("幻灯片播放中")
              }
              .font(.system(size: 14, weight: .semibold))
              .padding(.horizontal, 14).padding(.vertical, 8)
              .background(.ultraThinMaterial, in: Capsule())
              .environment(\.colorScheme, .dark)
            }
            Spacer()
          }
          .padding(.horizontal, 36).padding(.top, 28)
          Spacer()
        }
      }

      // Bottom translucent remote-native HUD (no mouse-only close button)
      if controller.mode != .audio && (controller.hudVisible || !controller.message.isEmpty || controller.icloudProgress != nil) {
        VStack(spacing: 0) {
          Spacer()
          VStack(alignment: .leading, spacing: 12) {
            if controller.mode == .video && controller.duration > 0 {
              HStack(spacing: 14) {
                Image(systemName: controller.paused ? "pause.fill" : "play.fill")
                  .font(.system(size: 16, weight: .semibold))
                Text(timeLabel(controller.elapsed)).font(.system(size: 14).monospacedDigit()).foregroundStyle(.white.opacity(0.85))
                GeometryReader { geo in
                  ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.22))
                    Capsule().fill(.white.opacity(0.95))
                      .frame(width: geo.size.width * min(1, max(0, controller.elapsed / max(0.1, controller.duration))))
                  }
                }.frame(height: 5)
                Text(timeLabel(controller.duration)).font(.system(size: 14).monospacedDigit()).foregroundStyle(.white.opacity(0.85))
              }
            }
            HStack(spacing: 14) {
              if let pos = controller.itemPosition {
                Text("\(pos.index + 1) / \(pos.total)")
                  .font(.system(size: 15, weight: .semibold).monospacedDigit())
                  .foregroundStyle(.white.opacity(0.9))
              }
              if let details = controller.details {
                if !details.dateText.isEmpty {
                  Text(details.dateText).font(.system(size: 16, weight: .medium))
                }
                Text(details.badgeText)
                  .font(.system(size: 13, weight: .semibold))
                  .padding(.horizontal, 10).padding(.vertical, 4)
                  .background(.white.opacity(0.16), in: Capsule())
                if details.isFavorite {
                  Image(systemName: "heart.fill").foregroundStyle(.pink).font(.system(size: 14))
                }
                if !details.resolutionText.isEmpty {
                  Text(details.resolutionText).font(.system(size: 14)).foregroundStyle(.white.opacity(0.65))
                }
              }
              if let pct = controller.icloudProgress {
                HStack(spacing: 6) {
                  ProgressView().controlSize(.mini).tint(.white)
                  Text("iCloud \(Int(pct * 100))%").font(.system(size: 14)).foregroundStyle(.white.opacity(0.85))
                }
              }
              if !controller.message.isEmpty {
                Text(controller.message).font(.system(size: 15)).foregroundStyle(.orange)
              }
              Spacer()
              Text(controller.mode == .video
                ? "确认 播放/暂停  ·  ← → 快进/快退  ·  ↑ ↓ 上下项"
                : (controller.mode == .livePhoto
                  ? "← → 切换  ·  确认 重播实况  ·  ↑ ↓ 隐藏信息"
                  : "← → 切换  ·  确认 幻灯片  ·  ↑ ↓ 隐藏信息"))
                .font(.system(size: 14))
                .foregroundStyle(.white.opacity(0.72))
            }
          }
          .padding(.horizontal, 36).padding(.vertical, 22)
          .background(
            LinearGradient(
              colors: [.clear, .black.opacity(0.72), .black.opacity(0.88)],
              startPoint: .top,
              endPoint: .bottom
            )
          )
        }
        .transition(.opacity)
        .animation(.easeInOut(duration: 0.25), value: controller.hudVisible)
      }
    }
    .foregroundStyle(.white)
  }
}
