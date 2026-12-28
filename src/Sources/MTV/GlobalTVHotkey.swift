import AppKit
import Carbon.HIToolbox
import Foundation

/// Registers a zero-permission Carbon global hotkey (⌃⌥⌘T) so the Bluetooth remote's TV key
/// (mapped via SayAll / RemoteMic) brings MacTV straight to the front from any app or fullscreen game.
@MainActor final class GlobalTVHotkey {
  static let shared = GlobalTVHotkey()
  private var hotKeyRef: EventHotKeyRef?
  private var handlerRef: EventHandlerRef?

  func register() {
    guard !CommandLine.arguments.contains("--ui-smoke"), hotKeyRef == nil else { return }

    var eventType = EventTypeSpec(
      eventClass: OSType(kEventClassKeyboard),
      eventKind: UInt32(kEventHotKeyPressed)
    )

    let status = InstallEventHandler(
      GetApplicationEventTarget(),
      { _, event, _ -> OSStatus in
        var hotKeyID = EventHotKeyID()
        let err = GetEventParameter(
          event,
          EventParamName(kEventParamDirectObject),
          EventParamType(typeEventHotKeyID),
          nil,
          MemoryLayout<EventHotKeyID>.size,
          nil,
          &hotKeyID
        )
        if err == noErr && hotKeyID.id == 1 {
          DispatchQueue.main.async {
            GlobalTVHotkey.shared.bringMacTVToFront()
          }
        }
        return noErr
      },
      1,
      &eventType,
      nil,
      &handlerRef
    )
    guard status == noErr else { return }

    let hotKeyID = EventHotKeyID(signature: 0x4D545631, id: 1) // 'MTV1'
    let modifiers = UInt32(controlKey | optionKey | cmdKey)
    RegisterEventHotKey(
      UInt32(kVK_ANSI_T),
      modifiers,
      hotKeyID,
      GetApplicationEventTarget(),
      0,
      &hotKeyRef
    )
  }

  func bringMacTVToFront() {
    NSApp.activate(ignoringOtherApps: true)
    if let win = NSApp.windows.first(where: { $0.identifier?.rawValue == "MTVMainWindow" }) ?? NSApp.windows.first {
      if win.isMiniaturized { win.deminiaturize(nil) }
      win.makeKeyAndOrderFront(nil)
    }
  }
}
