import Foundation

public enum PlaybackVolumeControl {
  public static let maxVolume: Float = 2.0
  public static let standardVolume: Float = 1.0
  public static let step: Float = 0.1
  public static let preferenceKey = "mtv.audio.volume"

  public static func clamped(_ value: Float) -> Float {
    guard value.isFinite else { return standardVolume }
    return min(maxVolume, max(0, value))
  }

  public static func restored(_ saved: Float?) -> Float {
    guard let saved, saved.isFinite, saved > 0 else { return standardVolume }
    return clamped(saved)
  }

  /// Compute system gain applied to app-level playback volume.
  /// Independent non-default outputs (such as an explicitly chosen HDMI TV while built-in
  /// speakers remain the macOS default) must not be attenuated by the default device's volume.
  public static func effectiveSystemGain(
    targetIsSystemDefault: Bool,
    targetHasHardwareVolume: Bool,
    observedSystemVolume: Float?,
    observedSystemMute: Bool
  ) -> Float {
    guard targetIsSystemDefault, !targetHasHardwareVolume else { return 1 }
    if observedSystemMute { return 0 }
    guard let observedSystemVolume, observedSystemVolume.isFinite else { return 1 }
    return min(1, max(0, observedSystemVolume))
  }

  /// Apply linear gain with smooth soft-knee limiting above 0.88 so boosted dialogue
  /// stays loud on HDMI TVs without harsh digital clipping.
  public static func softClip(_ sample: Float, gain: Float) -> Float {
    let scaled = sample * gain
    guard gain > 1.001 else { return scaled }
    let knee: Float = 0.88
    let ceiling: Float = 0.985
    let headroom = ceiling - knee
    let magnitude = abs(scaled)
    if magnitude <= knee { return scaled }
    let excess = (magnitude - knee) / headroom
    let limited = knee + headroom * tanhf(excess)
    return scaled < 0 ? -limited : limited
  }
}
