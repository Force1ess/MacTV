import AppKit
import ApplicationServices
import CoreBluetooth
import CoreServices
import Foundation
import MTVCore
import Photos

/// Centralized macOS TCC permission manager.
/// Core rule: runtime browsing NEVER pops permission dialogs.
/// Permissions are requested ONLY during onboarding (SetupGuide) or plugin installation.
enum SystemPermissions {
  enum State: Equatable, Sendable {
    case granted
    case notRequested
    case denied

    var label: String {
      switch self {
      case .granted: return "已授权"
      case .notRequested: return "去授权"
      case .denied: return "前往系统设置"
      }
    }
  }

  // MARK: - Non-Prompting Status Checks (Safe Anytime)

  static func photosStatus() -> State {
    switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
    case .authorized, .limited: return .granted
    case .notDetermined: return .notRequested
    case .denied, .restricted: return .denied
    @unknown default: return .denied
    }
  }

  static func appleMusicStatus() -> State {
    var target = AEAddressDesc()
    let bundleID = "com.apple.Music"
    let created = bundleID.withCString { cstr in
      AECreateDesc(typeApplicationBundleID, cstr, strlen(cstr), &target)
    }
    guard created == noErr else { return .notRequested }
    defer { AEDisposeDesc(&target) }

    // askUserIfNeeded = false: NEVER triggers a macOS TCC popup!
    let status = AEDeterminePermissionToAutomateTarget(&target, typeWildCard, typeWildCard, false)
    switch status {
    case noErr:
      return .granted
    case OSStatus(errAEEventWouldRequireUserConsent):
      return .notRequested
    case OSStatus(procNotFound):
      // Music.app not running yet; treat as notRequested rather than denied
      return .notRequested
    default:
      return .denied
    }
  }

  static func bluetoothStatus() -> State {
    switch CBManager.authorization {
    case .allowedAlways: return .granted
    case .notDetermined: return .notRequested
    case .denied, .restricted: return .denied
    @unknown default: return .denied
    }
  }

  static func accessibilityStatus() -> State {
    AXIsProcessTrusted() ? .granted : .notRequested
  }

  // MARK: - Explicit Onboarding / Install-Time Requests ONLY

  @discardableResult
  static func requestPhotosForSetup() async -> State {
    let current = photosStatus()
    if current == .granted { return .granted }
    if current == .denied {
      openPrivacyPane("Privacy_Photos")
      return .denied
    }
    let result = await withCheckedContinuation { cont in
      PHPhotoLibrary.requestAuthorization(for: .readWrite) { status in
        cont.resume(returning: status)
      }
    }
    return (result == .authorized || result == .limited) ? .granted : .denied
  }

  @discardableResult
  static func requestAppleMusicForSetup() async -> State {
    let current = appleMusicStatus()
    if current == .granted { return .granted }
    if current == .denied {
      openPrivacyPane("Privacy_Automation")
      return .denied
    }
    // Ensure Music.app is running in background (without stealing focus) so TCC can prompt cleanly
    if NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Music").isEmpty {
      let config = NSWorkspace.OpenConfiguration()
      config.activates = false
      config.hides = true
      if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Music") {
        _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: config)
        try? await Task.sleep(for: .milliseconds(800))
      }
    }
    let state: State = await Task.detached(priority: .userInitiated) {
      var target = AEAddressDesc()
      let bundleID = "com.apple.Music"
      let created = bundleID.withCString { cstr in
        AECreateDesc(typeApplicationBundleID, cstr, strlen(cstr), &target)
      }
      guard created == noErr else { return .denied }
      defer { AEDisposeDesc(&target) }
      let status = AEDeterminePermissionToAutomateTarget(&target, typeWildCard, typeWildCard, true)
      return status == noErr ? .granted : .denied
    }.value
    if state == .denied { openPrivacyPane("Privacy_Automation") }
    return state
  }

  static func requestAccessibilityForSetup() {
    if !AXIsProcessTrusted() {
      openPrivacyPane("Privacy_Accessibility")
    }
  }

  static func requestAllBundledPermissionsForSetup() async {
    _ = await requestPhotosForSetup()
    _ = await requestAppleMusicForSetup()
  }

  /// Called ONLY when installing/approving a plugin in PluginManager.
  static func requestForPluginInstall(_ manifest: PluginManifest) async {
    guard !CommandLine.arguments.contains("--ui-smoke") else { return }
    let libs = Set(manifest.nativeLibraries ?? [])
    if libs.contains("photos") {
      _ = await requestPhotosForSetup()
    }
    if libs.contains("music") {
      _ = await requestAppleMusicForSetup()
    }
    if manifest.applicationLaunch != nil && !AXIsProcessTrusted() {
      requestAccessibilityForSetup()
    }
  }

  static func openPrivacyPane(_ pane: String) {
    let allowed = [
      "Privacy_AllFiles", "Privacy_FilesAndFolders", "Privacy_Photos",
      "Privacy_Automation", "Privacy_Accessibility", "Privacy_Bluetooth"
    ]
    guard allowed.contains(pane),
          let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?" + pane) else { return }
    NSWorkspace.shared.open(url)
  }
}
