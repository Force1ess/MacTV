import Foundation

/// Rewrites HLS (.m3u8) playlists so every sub-playlist, initialization map, key, and segment
/// routes through the local loopback proxy while strictly enforcing the plugin's allowed playback domains.
public enum HLSPlaylistRewriter {
  public static func isPlaylistURL(_ url: URL) -> Bool {
    url.pathExtension.lowercased() == "m3u8"
  }

  public static func isAllowed(_ url: URL, allowedDomains: [String]) -> Bool {
    guard url.scheme?.lowercased() == "https",
      let host = url.host?.lowercased(), !host.isEmpty
    else { return false }
    if let port = url.port, port != 443 { return false }
    return allowedDomains.contains { raw in
      let domain = raw.lowercased()
      return host == domain || host.hasSuffix("." + domain)
    }
  }

  public static func rewrite(
    playlist: String,
    baseURL: URL,
    allowedDomains: [String],
    register: (URL, Bool) throws -> String
  ) throws -> String {
    guard playlist.utf8.count <= 4_000_000 else {
      throw MTVError.message("HLS 播放列表超出大小限制")
    }
    var output: [String] = []
    let lines = playlist.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
    for rawLine in lines {
      let line = String(rawLine)
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      if trimmed.isEmpty {
        output.append("")
        continue
      }
      if trimmed.hasPrefix("#") {
        if trimmed.contains("URI=\"") {
          output.append(try rewriteAttributeURIs(in: line, baseURL: baseURL, allowedDomains: allowedDomains, register: register))
        } else {
          output.append(line)
        }
        continue
      }
      guard let resolved = URL(string: trimmed, relativeTo: baseURL)?.absoluteURL,
        isAllowed(resolved, allowedDomains: allowedDomains)
      else {
        throw MTVError.message("HLS 包含未授权的媒体地址")
      }
      let localPath = try register(resolved, isPlaylistURL(resolved))
      output.append(localPath)
    }
    return output.joined(separator: "\n")
  }

  private static func rewriteAttributeURIs(
    in line: String,
    baseURL: URL,
    allowedDomains: [String],
    register: (URL, Bool) throws -> String
  ) throws -> String {
    let pattern = try NSRegularExpression(pattern: #"URI="([^"]+)""#)
    let ns = line as NSString
    let matches = pattern.matches(in: line, range: NSRange(location: 0, length: ns.length))
    guard !matches.isEmpty else { return line }
    var result = line
    for match in matches.reversed() {
      let uriRange = match.range(at: 1)
      let rawURI = ns.substring(with: uriRange)
      guard let resolved = URL(string: rawURI, relativeTo: baseURL)?.absoluteURL,
        isAllowed(resolved, allowedDomains: allowedDomains)
      else {
        throw MTVError.message("HLS 包含未授权的附属资源地址")
      }
      let localPath = try register(resolved, isPlaylistURL(resolved))
      let swiftRange = Range(uriRange, in: result)!
      result.replaceSubrange(swiftRange, with: localPath)
    }
    return result
  }
}
