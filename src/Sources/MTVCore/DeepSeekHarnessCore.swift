import Foundation

public enum DeepSeekProviderKind: String, CaseIterable, Codable, Sendable {
  case deepseekOfficial = "deepseek-official"
  case openaiCompatible = "custom-openai"

  public var displayName: String {
    switch self {
    case .deepseekOfficial: "DeepSeek 官方"
    case .openaiCompatible: "OpenAI 兼容接口"
    }
  }

  public var defaultModel: String {
    switch self {
    case .deepseekOfficial: "deepseek-flash"
    case .openaiCompatible: "deepseek-chat"
    }
  }

  public var defaultBaseURL: String {
    switch self {
    case .deepseekOfficial: "https://api.deepseek.com/anthropic"
    case .openaiCompatible: "https://api.deepseek.com/v1"
    }
  }

  public var suggestedModels: [String] {
    switch self {
    case .deepseekOfficial: ["deepseek-flash", "deepseek-v4-pro", "deepseek-chat", "deepseek-reasoner"]
    case .openaiCompatible: ["deepseek-chat", "deepseek-reasoner", "gpt-4o-mini"]
    }
  }
}

public struct DeepSeekHarnessConfig: Equatable, Codable, Sendable {
  public var provider: DeepSeekProviderKind
  public var model: String
  public var baseURL: String
  public var reasoningEffort: String

  public init(
    provider: DeepSeekProviderKind = .deepseekOfficial,
    model: String = DeepSeekProviderKind.deepseekOfficial.defaultModel,
    baseURL: String = "",
    reasoningEffort: String = "off"
  ) {
    self.provider = provider
    self.model = model
    self.baseURL = baseURL
    self.reasoningEffort = reasoningEffort
  }

  public var effectiveModel: String {
    let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? provider.defaultModel : trimmed
  }

  public var effectiveBaseURL: String {
    let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? provider.defaultBaseURL : trimmed
  }

  public var normalizedBaseURL: URL? {
    guard let url = URL(string: effectiveBaseURL),
          let scheme = url.scheme?.lowercased(),
          scheme == "http" || scheme == "https",
          let host = url.host, !host.isEmpty else {
      return nil
    }
    return url
  }
}

public enum DeepSeekHarnessPatchBuilder {
  private static func yamlSingleQuoted(_ raw: String) -> String {
    "'" + raw.replacingOccurrences(of: "'", with: "''") + "'"
  }

  /// Generates a Cordis patch YAML for `dsh --profile sdk-minimal --patch ...`.
  /// Security invariants:
  /// - Disables shell & filesystem tools (`persistent-bash`, `persistent-pwsh`, `tool-fs`) so a TV assistant
  ///   cannot run arbitrary host commands.
  /// - Never writes any API key or token into the patch YAML (secrets are supplied strictly via process env).
  public static func buildPatchYAML(pluginPath: String, config: DeepSeekHarnessConfig) -> String {
    let cleanPlugin = pluginPath.trimmingCharacters(in: .whitespacesAndNewlines)
    var lines: [String] = [
      "- id: persistent-bash",
      "  disabled: true",
      "- id: persistent-pwsh",
      "  disabled: true",
      "- id: tool-fs",
      "  disabled: true",
      "- id: system-prompt",
      "  config:",
      "    includeHarnessIdentity: false",
      "    includeRuntimeContext: false",
      "    personaPrefix: '你是 MacTV 客厅中枢控制助手，运行在 DeepSeek Harness 上。'",
    ]

    var inserts: [String] = [
      "    - id: mactv-control",
      "      name: \(yamlSingleQuoted(cleanPlugin))",
    ]

    if config.provider == .openaiCompatible {
      let model = config.effectiveModel
      let baseURL = config.normalizedBaseURL?.absoluteString ?? DeepSeekProviderKind.openaiCompatible.defaultBaseURL
      inserts.append(contentsOf: [
        "    - id: llm-mactv-custom",
        "      name: '@deepseek-ai/dsh-llm-pi-ai'",
        "      config:",
        "        providers:",
        "          custom-openai:",
        "            displayName: 'OpenAI Compatible'",
        "            apiKeyEnv: 'MACTV_CUSTOM_LLM_API_KEY'",
        "            api: 'openai-completions'",
        "            baseURL: \(yamlSingleQuoted(baseURL))",
        "            models:",
        "              - id: \(yamlSingleQuoted(model))",
        "                name: \(yamlSingleQuoted(model))",
        "                contextWindow: 131072",
      ])
    }

    lines.append("- insert:")
    lines.append(contentsOf: inserts)
    return lines.joined(separator: "\n") + "\n"
  }
}

public enum DeepSeekHarnessWireEvent: Equatable, Sendable {
  case response(id: Int, result: [String: String], errorMessage: String?)
  case sessionStatus(sessionId: String, status: String)
  case toolCall(sessionId: String, callId: String, name: String, arguments: String)
  case toolResult(sessionId: String, callId: String, toolName: String, content: String, isError: Bool)
  case assistantMessage(sessionId: String, text: String)
  case turnEnd(sessionId: String, reason: String)
  case ignored
}

public enum DeepSeekJSONRPCProtocol {
  public static func encodeRequest(id: Int, method: String, params: [String: Any]) throws -> Data {
    let payload: [String: Any] = [
      "jsonrpc": "2.0",
      "id": id,
      "method": method,
      "params": params,
    ]
    var data = try JSONSerialization.data(withJSONObject: payload, options: [])
    data.append(0x0A) // newline-delimited JSON-RPC framing
    return data
  }

  public static func encodeInitialize(id: Int, cwd: String, config: DeepSeekHarnessConfig) throws -> Data {
    var params: [String: Any] = [
      "cwd": cwd,
      "provider": config.provider.rawValue,
      "model": config.effectiveModel,
    ]
    let effort = config.reasoningEffort.trimmingCharacters(in: .whitespacesAndNewlines)
    if !effort.isEmpty && config.provider == .deepseekOfficial {
      params["reasoningEffort"] = effort
    }
    return try encodeRequest(id: id, method: "initialize", params: params)
  }

  public static func encodeSessionPrompt(id: Int, sessionId: String, text: String) throws -> Data {
    let params: [String: Any] = [
      "sessionId": sessionId,
      "contentBlocks": [
        ["type": "text", "text": text]
      ],
    ]
    return try encodeRequest(id: id, method: "session/prompt", params: params)
  }

  public static func encodeSessionWait(id: Int, sessionId: String) throws -> Data {
    try encodeRequest(id: id, method: "session/wait", params: ["sessionId": sessionId])
  }

  public static func encodeShutdown(id: Int) throws -> Data {
    try encodeRequest(id: id, method: "shutdown", params: [:])
  }

  public static func parseLine(_ line: String) -> DeepSeekHarnessWireEvent {
    let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty,
          let data = trimmed.data(using: .utf8),
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      return .ignored
    }

    // 1. JSON-RPC Response (has "id", no "method")
    if let id = obj["id"] as? Int, obj["method"] == nil {
      if let err = obj["error"] as? [String: Any] {
        let msg = (err["message"] as? String) ?? "未知 RPC 错误"
        return .response(id: id, result: [:], errorMessage: msg)
      }
      var flatResult: [String: String] = [:]
      if let res = obj["result"] as? [String: Any] {
        if let info = res["serverInfo"] as? [String: Any] {
          flatResult["serverName"] = info["name"] as? String
          flatResult["serverVersion"] = info["version"] as? String
        }
        if let msgId = res["messageId"] as? String {
          flatResult["messageId"] = msgId
        }
      }
      return .response(id: id, result: flatResult, errorMessage: nil)
    }

    // 2. JSON-RPC Notification (has "method")
    guard let method = obj["method"] as? String,
          let params = obj["params"] as? [String: Any] else {
      return .ignored
    }

    if method == "session.status" {
      let sid = (params["sessionId"] as? String) ?? ""
      let status = (params["status"] as? String) ?? ""
      return .sessionStatus(sessionId: sid, status: status)
    }

    if method == "session.event",
       let sid = params["sessionId"] as? String,
       let event = params["event"] as? [String: Any],
       let eventType = event["type"] as? String {
      let body = (event["data"] as? [String: Any]) ?? event

      switch eventType {
      case "tool/call":
        let callId = (body["callId"] as? String) ?? ""
        let name = (body["name"] as? String) ?? ""
        let args = (body["arguments"] as? String) ?? ""
        return .toolCall(sessionId: sid, callId: callId, name: name, arguments: args)

      case "tool/result":
        let msg = (body["message"] as? [String: Any]) ?? [:]
        let callId = (msg["toolCallId"] as? String) ?? (body["callId"] as? String) ?? ""
        let toolName = (msg["toolName"] as? String) ?? (msg["name"] as? String) ?? ""
        let isError = (msg["isError"] as? Bool) ?? (body["error"] != nil)
        let text = extractText(from: msg["content"])
        return .toolResult(sessionId: sid, callId: callId, toolName: toolName, content: text, isError: isError)

      case "assistant/message":
        let msg = (body["message"] as? [String: Any]) ?? [:]
        let text = extractText(from: msg["content"])
        return .assistantMessage(sessionId: sid, text: text)

      case "turn/end":
        let reason = (body["reason"] as? String) ?? "stop"
        return .turnEnd(sessionId: sid, reason: reason)

      default:
        return .ignored
      }
    }

    return .ignored
  }

  private static func extractText(from content: Any?) -> String {
    if let s = content as? String { return s }
    if let blocks = content as? [[String: Any]] {
      return blocks.compactMap { block -> String? in
        guard (block["type"] as? String) == "text" else { return nil }
        return block["text"] as? String
      }.joined()
    }
    return ""
  }

  public static func displayLabel(forToolName name: String) -> String {
    switch name {
    case "mactv_get_state": return "读取当前状态"
    case "mactv_navigate_tab": return "切换标签页"
    case "mactv_open_plugin": return "打开插件"
    case "mactv_open_app": return "启动应用"
    case "mactv_search": return "执行搜索"
    case "mactv_select_item": return "打开内容"
    case "mactv_switch_feed": return "切换频道/排序"
    case "mactv_playback_control": return "控制播放"
    case "mactv_episode_control": return "切换选集"
    case "mactv_iptv_channel": return "切换直播频道"
    case "mactv_playback_quality": return "切换清晰度"
    case "mactv_playback_tracks": return "切换音轨/字幕"
    case "mactv_volume_control": return "调节音量"
    case "mactv_navigation_action": return "界面导航"
    case "mactv_system_settings": return "系统设置"
    default: return name
    }
  }
}
