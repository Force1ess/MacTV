import Foundation

/// POST is opt-in for exact endpoints bundled and reviewed with the plugin.
public struct PluginPOSTEndpoint: Codable {
  public var host: String
  public var path: String
  /// Optional request body encoding: "json" (default) or "form" (application/x-www-form-urlencoded).
  public var encoding: String? = nil
  /// Optional cookie name injected natively as a CSRF token into the POST payload; never exposed to JS.
  public var csrfCookie: String? = nil
  /// Optional payload field name for the injected CSRF token (defaults to "csrf").
  public var csrfField: String? = nil
  /// Optional allowlist of plugin actions (e.g. ["manage"]) permitted to call this POST endpoint.
  public var actions: [String]? = nil

  public init(
    host: String, path: String, encoding: String? = nil,
    csrfCookie: String? = nil, csrfField: String? = nil, actions: [String]? = nil
  ) {
    self.host = host
    self.path = path
    self.encoding = encoding
    self.csrfCookie = csrfCookie
    self.csrfField = csrfField
    self.actions = actions
  }

  public func validate(domains: [String], authentication: PluginAuthentication? = nil) throws {
    guard domains.contains(host), path.hasPrefix("/"), !path.contains(".."),
      !path.contains("?"), !path.contains("#"), !path.contains("%"), !path.contains("\\"),
      !path.contains("//"), path.unicodeScalars.allSatisfy({ $0.value >= 33 && $0.value < 127 })
    else { throw MTVError.message("插件 POST 端点声明无效") }
    if let encoding {
      guard encoding == "json" || encoding == "form" else {
        throw MTVError.message("插件 POST 编码方式声明无效")
      }
    }
    if let csrfCookie {
      guard csrfCookie.range(of: #"^[A-Za-z0-9_-]{1,80}$"#, options: .regularExpression) != nil else {
        throw MTVError.message("插件 CSRF 凭据声明无效")
      }
      if let authentication {
        guard authentication.cookieNames.contains(csrfCookie),
          authentication.sessionDomains.contains(host)
        else { throw MTVError.message("插件 CSRF 凭据不在已声明的会话范围内") }
      }
    }
    if let csrfField {
      guard csrfCookie != nil,
        csrfField.range(of: #"^[A-Za-z0-9_]{1,40}$"#, options: .regularExpression) != nil
      else { throw MTVError.message("插件 CSRF 字段声明无效") }
    }
    if let actions {
      guard !actions.isEmpty,
        actions.allSatisfy({ ["browse", "search", "resolve", "login", "manage"].contains($0) })
      else { throw MTVError.message("插件 POST 操作范围声明无效") }
    }
  }

  public func permits(_ url: URL, action: String? = nil) -> Bool {
    guard NetworkPolicy.permits(url, domains: [host]),
      url.path == path, url.standardized.path == path
    else { return false }
    if let actions {
      guard let action, actions.contains(action) else { return false }
    }
    return true
  }
}
