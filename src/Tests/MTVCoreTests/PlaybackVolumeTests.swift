import Foundation
import Testing
@testable import MTVCore

struct PlaybackVolumeTests {
  @Test func volumeClampsWithinBoostRangeAndRestoresSafely() {
    #expect(PlaybackVolumeControl.clamped(-0.5) == 0)
    #expect(PlaybackVolumeControl.clamped(1.5) == 1.5)
    #expect(PlaybackVolumeControl.clamped(3.5) == PlaybackVolumeControl.maxVolume)
    #expect(PlaybackVolumeControl.clamped(.nan) == PlaybackVolumeControl.standardVolume)
    #expect(PlaybackVolumeControl.restored(nil) == 1.0)
    #expect(PlaybackVolumeControl.restored(0) == 1.0)
    #expect(PlaybackVolumeControl.restored(1.6) == 1.6)
  }

  @Test func independentHDMIOutputIsNotAttenuatedByDefaultSpeakerVolume() {
    // Explicitly selected HDMI TV when Mac mini built-in speaker is still the system default
    let independent = PlaybackVolumeControl.effectiveSystemGain(
      targetIsSystemDefault: false,
      targetHasHardwareVolume: false,
      observedSystemVolume: 0.25,
      observedSystemMute: true
    )
    #expect(independent == 1.0)

    // System default device with hardware volume also returns 1.0 (avoid double attenuation)
    let hardwareDefault = PlaybackVolumeControl.effectiveSystemGain(
      targetIsSystemDefault: true,
      targetHasHardwareVolume: true,
      observedSystemVolume: 0.4,
      observedSystemMute: false
    )
    #expect(hardwareDefault == 1.0)

    // System default HDMI without hardware volume follows observed system volume/mute
    let softwareDefault = PlaybackVolumeControl.effectiveSystemGain(
      targetIsSystemDefault: true,
      targetHasHardwareVolume: false,
      observedSystemVolume: 0.5,
      observedSystemMute: false
    )
    #expect(softwareDefault == 0.5)
    let mutedDefault = PlaybackVolumeControl.effectiveSystemGain(
      targetIsSystemDefault: true,
      targetHasHardwareVolume: false,
      observedSystemVolume: 0.5,
      observedSystemMute: true
    )
    #expect(mutedDefault == 0.0)
  }

  @Test func softClipBoostsQuietAudioWithoutExceedingUnity() {
    #expect(abs(PlaybackVolumeControl.softClip(0.3, gain: 1.0) - 0.3) < 0.0001)
    #expect(abs(PlaybackVolumeControl.softClip(0.3, gain: 2.0) - 0.6) < 0.0001)
    let loudPos = PlaybackVolumeControl.softClip(0.95, gain: 2.0)
    let loudNeg = PlaybackVolumeControl.softClip(-0.95, gain: 2.0)
    #expect(loudPos > 0.88 && loudPos < 1.0)
    #expect(loudNeg < -0.88 && loudNeg > -1.0)
    #expect(abs(loudPos + loudNeg) < 0.0001)
  }
}
