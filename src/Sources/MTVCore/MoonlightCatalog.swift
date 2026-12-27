import Foundation

public struct MoonlightHostConfig: Codable, Equatable, Identifiable, Sendable {
  public var id: String { host.lowercased() }
  public var host: String
  public var name: String
  public var resolution: String
  public var fps: Int
  public var bitrateKbps: Int

  public init(host: String, name: String? = nil, resolution: String = "1080", fps: Int = 60, bitrateKbps: Int = 40000) {
    self.host = host.trimmingCharacters(in: .whitespacesAndNewlines)
    let cleanedName = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    self.name = cleanedName.isEmpty ? self.host : cleanedName
    self.resolution = resolution
    self.fps = fps
    self.bitrateKbps = bitrateKbps
  }
}

public enum MoonlightQualityPreset: String, CaseIterable, Sendable {
  case hd60 = "1080p60"
  case hd120 = "1080p120"
  case uhd60 = "4k60"
  case uhd120 = "4k120"

  public var title: String {
    switch self {
    case .hd60: "1080p · 60 FPS"
    case .hd120: "1080p · 120 FPS"
    case .uhd60: "4K · 60 FPS"
    case .uhd120: "4K · 120 FPS"
    }
  }

  public var resolutionArg: String {
    switch self {
    case .hd60, .hd120: "1080"
    case .uhd60, .uhd120: "2160"
    }
  }

  public var fps: Int {
    switch self {
    case .hd60, .uhd60: 60
    case .hd120, .uhd120: 120
    }
  }

  public var bitrateKbps: Int {
    switch self {
    case .hd60: 30000
    case .hd120: 50000
    case .uhd60: 60000
    case .uhd120: 90000
    }
  }
}

public enum MoonlightCatalog {
  public static let bundleID = "com.moonlight-stream.Moonlight"

  public static func isValidHost(_ raw: String) -> Bool {
    let host = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !host.isEmpty, host.count <= 128, !host.hasPrefix("-") else { return false }
    let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-:")
    return host.unicodeScalars.allSatisfy { allowed.contains($0) }
  }

  public static func parseAppList(_ output: String) -> [String] {
    var seen = Set<String>()
    var apps: [String] = []
    for raw in output.split(whereSeparator: \.isNewline) {
      let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !line.isEmpty else { continue }
      let lower = line.lowercased()
      if lower.hasPrefix("redirecting log")
        || lower.hasPrefix("searching for")
        || lower.hasPrefix("connecting to")
        || lower.hasPrefix("failed")
        || lower.hasPrefix("error")
        || lower.hasPrefix("unable to")
        || lower.hasPrefix("qt.")
        || lower.hasPrefix("sdl")
      {
        continue
      }
      if seen.insert(line).inserted {
        apps.append(line)
      }
    }
    return apps
  }

  public static func listArguments(host: String) -> [String]? {
    guard isValidHost(host) else { return nil }
    return ["list", host.trimmingCharacters(in: .whitespacesAndNewlines)]
  }

  public static func streamArguments(host: String, app: String, preset: MoonlightQualityPreset) -> [String]? {
    let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
    let trimmedApp = app.trimmingCharacters(in: .whitespacesAndNewlines)
    guard isValidHost(trimmedHost), !trimmedApp.isEmpty, !trimmedApp.hasPrefix("-") else { return nil }
    return [
      "stream",
      "--resolution", preset.resolutionArg,
      "--fps", String(preset.fps),
      "--bitrate", String(preset.bitrateKbps),
      "--fullscreen",
      trimmedHost,
      trimmedApp,
    ]
  }
}
