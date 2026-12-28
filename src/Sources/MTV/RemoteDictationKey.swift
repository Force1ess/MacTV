import AppKit
import Foundation
import MTVCore

@MainActor final class RemoteDictationKey {
  let trigger: VoiceKeyBinding?
  init(defaults: UserDefaults = .standard) {
    if let data = defaults.data(forKey: "mactv.voice.remote-key.v1"),
      let saved = try? JSONDecoder().decode(VoiceKeyBinding.self, from: data), saved.isEligible {
      trigger = saved
    } else { trigger = Self.companionBinding() }
  }
  private static func companionBinding() -> VoiceKeyBinding? {
    let bundle = "com.hd838a.RemoteMic"
    guard NSWorkspace.shared.urlForApplication(withBundleIdentifier:bundle) != nil else { return nil }
    let mode = CFPreferencesCopyAppValue("voiceKeyMode" as CFString,bundle as CFString) as? String ?? "fn"
    let options: [String:(UInt16,NSEvent.ModifierFlags,String)] = ["fn":(63,.function,"Fn"),
      "left_command":(55,.command,"Left ⌘"),"right_command":(54,.command,"Right ⌘"),
      "left_option":(58,.option,"Left ⌥"),"right_option":(61,.option,"Right ⌥")]
    guard let (key,flags,label) = options[mode] else { return nil }
    return VoiceKeyBinding(keyCode:key,modifiers:flags,label:label)
  }
  /// Returns true when macOS already binds the Fn key natively to System Dictation
  /// (AppleDictationAutoEnable == 1 and SymbolicHotKey 164 enabled with Fn modifier 0x800000).
  /// In that case macOS WindowServer starts/stops Dictation directly on the first-responder NSTextView,
  /// so MacTV must NOT dispatch Edit → Start Dictation a second time on the same Fn press.
  private static func macOSHandlesFnDictationNatively() -> Bool {
    let autoEnable = CFPreferencesCopyAppValue("AppleDictationAutoEnable" as CFString, "com.apple.HIToolbox" as CFString) as? Int
    guard autoEnable == 1 else { return false }
    guard let hotkeys = CFPreferencesCopyAppValue("AppleSymbolicHotKeys" as CFString, "com.apple.symbolichotkeys" as CFString) as? [String: Any],
          let dictEntry = hotkeys["164"] as? [String: Any],
          let enabled = dictEntry["enabled"] as? Bool, enabled else { return false }
    if let value = dictEntry["value"] as? [String: Any],
       let params = value["parameters"] as? [Any],
       let first = params.first as? Int {
      return first == 8_388_608 // NSEvent.ModifierFlags.function (Fn)
    }
    return true
  }
  func consume(_ event: NSEvent, onTrigger: () -> Void) -> Bool {
    guard event.type == .keyDown || event.type == .flagsChanged,
      trigger?.matches(event) == true else { return false }
    if event.keyCode == 63 && Self.macOSHandlesFnDictationNatively() {
      return false
    }
    if event.type == .flagsChanged {
      guard let expected = VoiceKeyBinding.modifierKeys[event.keyCode],
        event.modifierFlags.intersection([.command,.control,.option,.shift,.function]) == expected else { return false }
    }
    if event.type != .keyDown || !event.isARepeat { onTrigger() }
    return true
  }
}
