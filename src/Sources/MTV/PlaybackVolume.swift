import AVFoundation
import MediaToolbox
import MTVCore
import SwiftUI
import os

final class AVAudioBoostController: @unchecked Sendable {
  private let gainLock = OSAllocatedUnfairLock<Float>(initialState: 1.0)
  private let attachedLock = OSAllocatedUnfairLock<Bool>(initialState: false)
  var gain: Float {
    get { gainLock.withLock { $0 } }
    set {
      let clamped = max(1.0, min(PlaybackVolumeControl.maxVolume, newValue.isFinite ? newValue : 1.0))
      gainLock.withLock { $0 = clamped }
    }
  }
  var hasAttachedTap: Bool {
    get { attachedLock.withLock { $0 } }
    set { attachedLock.withLock { $0 = newValue } }
  }

  func reset() {
    hasAttachedTap = false
    gain = 1.0
  }

  func attach(to item: AVPlayerItem, player: AVPlayer? = nil) {
    hasAttachedTap = false
    Task { @MainActor [weak self, weak item, weak player] in
      guard let self, let item else { return }
      do {
        let tracks = try await item.asset.loadTracks(withMediaType: .audio)
        guard !tracks.isEmpty else { return }
        let mix = AVMutableAudioMix()
        var params: [AVMutableAudioMixInputParameters] = []
        var anyTap = false
        for track in tracks {
          let input = AVMutableAudioMixInputParameters(track: track)
          if let tap = Self.makeTap(controller: self) {
            input.audioTapProcessor = tap
            anyTap = true
          }
          params.append(input)
        }
        guard anyTap else { return }
        mix.inputParameters = params
        item.audioMix = mix
        self.hasAttachedTap = true
        if let player, player.currentItem === item, self.gain > 1.001 {
          player.volume = 1.0
        }
      } catch {
        // HLS and streams that do not expose audio tracks use native AVPlayer.volume (>1.0 on macOS).
        self.hasAttachedTap = false
      }
    }
  }

  private static func makeTap(controller: AVAudioBoostController) -> MTAudioProcessingTap? {
    var callbacks = MTAudioProcessingTapCallbacks(
      version: kMTAudioProcessingTapCallbacksVersion_0,
      clientInfo: UnsafeMutableRawPointer(Unmanaged.passRetained(controller).toOpaque()),
      init: { _, clientInfo, tapStorageOut in
        tapStorageOut.pointee = clientInfo
      },
      finalize: { tap in
        let storage = MTAudioProcessingTapGetStorage(tap)
        Unmanaged<AVAudioBoostController>.fromOpaque(storage).release()
      },
      prepare: nil,
      unprepare: nil,
      process: { tap, numberFrames, _, bufferListInOut, numberFramesOut, flagsOut in
        let status = MTAudioProcessingTapGetSourceAudio(tap, numberFrames, bufferListInOut, flagsOut, nil, numberFramesOut)
        guard status == noErr else { return }
        let storage = MTAudioProcessingTapGetStorage(tap)
        let controller = Unmanaged<AVAudioBoostController>.fromOpaque(storage).takeUnretainedValue()
        let gain = controller.gain
        guard gain > 1.001 else { return }
        let buffers = UnsafeMutableAudioBufferListPointer(bufferListInOut)
        for buffer in buffers {
          guard let data = buffer.mData else { continue }
          let count = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size
          let samples = data.assumingMemoryBound(to: Float.self)
          for i in 0..<count {
            samples[i] = PlaybackVolumeControl.softClip(samples[i], gain: gain)
          }
        }
      }
    )
    var tap: MTAudioProcessingTap?
    let status = MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PostEffects, &tap)
    if status != noErr {
      if let clientInfo = callbacks.clientInfo {
        Unmanaged<AVAudioBoostController>.fromOpaque(clientInfo).release()
      }
      return nil
    }
    return tap
  }
}

extension AppModel {
  var systemPlaybackGain: Float {
    let context = AudioOutputHardware.targetVolumeContext()
    return PlaybackVolumeControl.effectiveSystemGain(
      targetIsSystemDefault: context.isSystemDefault,
      targetHasHardwareVolume: context.hasHardwareVolume,
      observedSystemVolume: observedSystemVolume,
      observedSystemMute: observedSystemMute
    )
  }
  var effectivePlaybackVolume: Float { playbackVolume * systemPlaybackGain }
  func adjustPlaybackVolume(_ delta: Float) {
    let next = PlaybackVolumeControl.clamped(((playbackVolume + delta) * 20).rounded() / 20)
    setPlaybackVolume(next)
  }
  func togglePlaybackMute() { setPlaybackVolume(playbackVolume > 0 ? 0 : max(0.2, lastNonzeroVolume)) }
  func applyAVPlayerVolume(_ avPlayer: AVPlayer, gain: Float) {
    let clamped = PlaybackVolumeControl.clamped(gain)
    avAudioBoost.gain = clamped > 1.0 ? clamped : 1.0
    if avAudioBoost.hasAttachedTap {
      avPlayer.volume = min(1.0, clamped)
    } else {
      // On macOS, AVPlayer.volume supports > 1.0 natively (essential for HLS streams like Bilibili/Quark
      // where MTAudioProcessingTap does not attach).
      avPlayer.volume = clamped
    }
  }
  func setPlaybackVolume(_ volume: Float) {
    guard volume.isFinite, (0...PlaybackVolumeControl.maxVolume).contains(volume) else { return }
    let effective = PlaybackVolumeControl.clamped(volume * systemPlaybackGain)
    let persist: (Float) -> Void = { value in
      if !CommandLine.arguments.contains("--ui-smoke"), value > 0 {
        UserDefaults.standard.set(value, forKey: PlaybackVolumeControl.preferenceKey)
      }
    }
    if !playbackPresented {
      playbackVolume = volume
      if volume > 0 { lastNonzeroVolume = volume; persist(volume) }
      return
    }
    if let engine = mpvEngine {
      Task { [weak self, weak engine] in
        guard let self, let engine else { return }
        do {
          try await engine.setVolume(effective)
          guard self.mpvEngine === engine else { return }
          self.playbackVolume = volume
          if volume > 0 { self.lastNonzeroVolume = volume; persist(volume) }
        } catch { if self.mpvEngine === engine { self.notice = error.localizedDescription } }
      }
    } else if let engine = vlcEngine {
      Task { [weak self, weak engine] in
        guard let self, let engine else { return }
        do {
          try await engine.setVolume(effective)
          guard self.vlcEngine === engine else { return }
          self.playbackVolume = volume
          if volume > 0 { self.lastNonzeroVolume = volume; persist(volume) }
        } catch { if self.vlcEngine === engine { self.notice = error.localizedDescription } }
      }
    } else if let player {
      applyAVPlayerVolume(player, gain: effective)
      playbackVolume = volume
      if volume > 0 { lastNonzeroVolume = volume; persist(volume) }
    } else {
      playbackVolume = volume
      if volume > 0 { lastNonzeroVolume = volume; persist(volume) }
    }
  }
}

struct PlaybackVolumePanel: View {
  @ObservedObject var model: AppModel
  private var percent: Int { Int((model.playbackVolume * 100).rounded()) }
  private var isBoosted: Bool { model.playbackVolume > 1.001 }
  var body: some View {
    ZStack {
      TVPopupBackdrop()
      VStack(spacing: 22) {
        HStack {
          Text(L("音量")).font(.system(size: 30, weight: .bold))
          Spacer()
          if isBoosted {
            Text(L("音量增强"))
              .font(.system(size: 14, weight: .semibold))
              .foregroundStyle(.orange)
              .padding(.horizontal, 12).padding(.vertical, 5)
              .background(.orange.opacity(0.16), in: Capsule())
          }
        }
        Text("\(percent)%")
          .font(.system(size: 52, weight: .semibold, design: .rounded)).monospacedDigit()
          .foregroundStyle(isBoosted ? .orange : .primary)
        VStack(spacing: 8) {
          GeometryReader { geo in
            let fraction = CGFloat(min(1, max(0, model.playbackVolume / PlaybackVolumeControl.maxVolume)))
            let standardX = geo.size.width * CGFloat(1.0 / PlaybackVolumeControl.maxVolume)
            ZStack(alignment: .leading) {
              Capsule().fill(.primary.opacity(0.16)).frame(height: 8)
              Capsule().fill(isBoosted ? Color.orange : Color.primary)
                .frame(width: max(0, geo.size.width * fraction), height: 8)
              Rectangle().fill(.primary.opacity(0.45)).frame(width: 2, height: 14)
                .offset(x: standardX - 1)
            }
          }.frame(height: 14)
          HStack {
            Text("0%"); Spacer(); Text("100%"); Spacer(); Text("\(Int(PlaybackVolumeControl.maxVolume * 100))%")
          }.font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary).monospacedDigit()
        }.frame(width: 440)
        HStack(spacing: 16) {
          ForEach(0..<3, id: \.self) { index in
            TVButton(selected: model.playbackVolumeSelection == index,
              action: { model.playbackVolumeSelection = index; model.handle(.select) },
              hover: { model.playbackVolumeSelection = index }) {
              Label(index == 0 ? L("减小") : (index == 1 ? (model.playbackVolume > 0 ? L("静音") : L("恢复")) : L("增大")),
                systemImage: index == 0 ? "speaker.minus" : (index == 1 ? (model.playbackVolume > 0 ? "speaker.slash" : "speaker.wave.2") : "speaker.plus"))
                .font(.system(size: 20, weight: .medium))
                .frame(minWidth: 132, minHeight: 54)
                .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
          }
        }
      }.padding(34).frame(width: 520).tvPopupSurface(radius: 28)
    }
  }
}
