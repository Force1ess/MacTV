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
    case .deepseekOfficial: ["deepseek-flash", "deepseek-chat", "deepseek-v4-pro", "deepseek-reasoner"]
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

/// Pure, deterministic routing of the remote microphone / voice key:
/// - Active text input -> voice dictation into the input field (never hijacks into AI assistant).
/// - No active text input -> summons or toggles the AI voice assistant.
public enum VoiceKeyRoute: Equatable, Sendable {
  case ignore
  case deferToSystemDictation
  case triggerAppDictation
  case triggerVoiceAssistant
}

public enum VoiceTriggerRouter {
  public static func route(
    keyboardVisible: Bool,
    keyboardSecret: Bool,
    loginPresented: Bool,
    isFnKey: Bool,
    macOSHandlesFnDictationNatively: Bool
  ) -> VoiceKeyRoute {
    guard !loginPresented else { return .ignore }
    if keyboardVisible {
      guard !keyboardSecret else { return .ignore }
      if isFnKey && macOSHandlesFnDictationNatively {
        return .deferToSystemDictation
      }
      return .triggerAppDictation
    }
    return .triggerVoiceAssistant
  }
}

/// Pure, deterministic speech endpointing state machine designed for both:
/// 1. Bluetooth push-to-talk virtual microphones (e.g. Xiaomi Remote via SayAll / MiRemoteV 2ch),
///    where active button hold produces non-zero ambient/voice audio and button release drops to pure digital zero.
/// 2. Always-on acoustic microphones (MacBook / USB mics), using voice energy + transcript stability VAD.
/// Never cuts a user off mid-sentence while live audio energy is still present.
public struct VoiceEndpointDetector: Sendable {
  public enum Decision: Equatable, Sendable {
    case keepListening
    case commit(reason: String)
    case timeoutNoSpeech
  }

  public let digitalZeroPeakThreshold: Float = 0.00018
  public let digitalZeroRMSThreshold: Float = 0.00006
  public let speechActivityRMSThreshold: Float = 0.010

  public let streamEndCommitDelay: TimeInterval = 0.65
  public let acousticSilenceCommitDelay: TimeInterval = 2.20
  public let initialNoSpeechTimeout: TimeInterval = 10.0

  public private(set) var startedAt: TimeInterval
  public private(set) var hasSeenNonZeroAudio = false
  public private(set) var hasSeenSpeechEnergy = false
  public private(set) var hasTranscript = false
  public private(set) var lastNonZeroAudioAt: TimeInterval
  public private(set) var lastSpeechActivityAt: TimeInterval
  public private(set) var lastTranscriptChangeAt: TimeInterval

  public init(startedAt: TimeInterval = 0) {
    self.startedAt = startedAt
    self.lastNonZeroAudioAt = startedAt
    self.lastSpeechActivityAt = startedAt
    self.lastTranscriptChangeAt = startedAt
  }

  public mutating func recordAudioFrame(rms: Float, peak: Float, at now: TimeInterval) {
    let isDigitalZero = peak < digitalZeroPeakThreshold && rms < digitalZeroRMSThreshold
    if !isDigitalZero {
      hasSeenNonZeroAudio = true
      lastNonZeroAudioAt = now
    }
    if rms >= speechActivityRMSThreshold {
      hasSeenSpeechEnergy = true
      lastSpeechActivityAt = now
    }
  }

  public mutating func recordTranscriptChange(at now: TimeInterval) {
    hasTranscript = true
    lastTranscriptChangeAt = now
  }

  public func evaluate(at now: TimeInterval) -> Decision {
    // Case 1: Virtual remote mic stream (MiRemoteV 2ch) was active and just dropped to pure digital zero
    // -> user released the remote voice button!
    if hasSeenNonZeroAudio {
      let digitalSilence = now - lastNonZeroAudioAt
      if digitalSilence >= streamEndCommitDelay {
        if hasTranscript {
          return .commit(reason: "remote-stream-ended")
        } else if digitalSilence >= 1.6 {
          return .timeoutNoSpeech
        }
      }
    }

    // Case 2: Acoustic VAD endpointing — ONLY commit when BOTH live voice energy AND transcript have been quiet
    if hasTranscript {
      let quietSinceSpeech = now - lastSpeechActivityAt
      let quietSinceText = now - lastTranscriptChangeAt
      if quietSinceSpeech >= acousticSilenceCommitDelay && quietSinceText >= acousticSilenceCommitDelay {
        return .commit(reason: "acoustic-silence")
      }
      return .keepListening
    }

    // Case 3: No transcript yet — wait generously while audio is still streaming
    let idleSinceStart = now - startedAt
    let idleSinceActivity = now - max(lastSpeechActivityAt, lastNonZeroAudioAt)
    if idleSinceStart >= initialNoSpeechTimeout && idleSinceActivity >= 2.5 {
      return .timeoutNoSpeech
    }
    return .keepListening
  }
}

/// Normalizes spoken Chinese TV channel names (e.g. "中央一台", "央视五套", "中央五加", "湖南台")
/// into canonical lookup terms so voice commands match IPTV playlists reliably.
public enum ChannelAliasNormalizer {
  private static let digitMap: [(String, String)] = [
    ("十七", "17"), ("十六", "16"), ("十五", "15"), ("十四", "14"), ("十三", "13"),
    ("十二", "12"), ("十一", "11"), ("十", "10"),
    ("一", "1"), ("二", "2"), ("三", "3"), ("四", "4"), ("五", "5"),
    ("六", "6"), ("七", "7"), ("八", "8"), ("九", "9"),
  ]

  private static let provinceAliases: [String: String] = [
    "湖南": "湖南卫视",
    "芒果": "湖南卫视",
    "芒果台": "湖南卫视",
    "浙江": "浙江卫视",
    "东方": "东方卫视",
    "上海东方": "东方卫视",
    "江苏": "江苏卫视",
    "荔枝台": "江苏卫视",
    "北京": "北京卫视",
    "广东": "广东卫视",
    "深圳": "深圳卫视",
    "安徽": "安徽卫视",
    "山东": "山东卫视",
    "天津": "天津卫视",
    "重庆": "重庆卫视",
    "四川": "四川卫视",
    "河南": "河南卫视",
    "湖北": "湖北卫视",
    "辽宁": "辽宁卫视",
    "黑龙江": "黑龙江卫视",
    "吉林": "吉林卫视",
    "江西": "江西卫视",
    "福建东南": "东南卫视",
    "东南": "东南卫视",
    "凤凰中文": "凤凰卫视中文台",
    "凤凰资讯": "凤凰卫视资讯台",
  ]

  public static func normalize(_ raw: String) -> String {
    var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !s.isEmpty else { return "" }

    // Strip common spoken filler suffixes/prefixes
    for prefix in ["打开", "播放", "切换到", "切到", "换到", "看", "收看"] {
      if s.hasPrefix(prefix), s.count > prefix.count {
        s = String(s.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
      }
    }

    let lower = s.lowercased()
    // Match CCTV spoken aliases: 中央一台 / 央视一套 / 中央5加 / cctv 5+ / cctv五套
    let cctvPrefixes = ["中央电视台", "中央", "央视", "cctv-", "cctv "]
    let hasCCTVPrefix = cctvPrefixes.contains(where: { lower.hasPrefix($0) }) || lower.hasPrefix("cctv")
    if hasCCTVPrefix {
      var rest = lower
      for p in ["中央电视台", "中央", "央视", "cctv-", "cctv ", "cctv"] {
        if rest.hasPrefix(p) {
          rest = String(rest.dropFirst(p.count))
          break
        }
      }
      var hasPlus = rest.contains("+") || rest.contains("加") || rest.contains("plus")
      rest = rest
        .replacingOccurrences(of: "加", with: "")
        .replacingOccurrences(of: "plus", with: "")
        .replacingOccurrences(of: "+", with: "")
        .replacingOccurrences(of: "频道", with: "")
        .replacingOccurrences(of: "综合", with: "")
        .replacingOccurrences(of: "财经", with: "")
        .replacingOccurrences(of: "综艺", with: "")
        .replacingOccurrences(of: "体育赛事", with: "")
        .replacingOccurrences(of: "体育", with: "")
        .replacingOccurrences(of: "电影", with: "")
        .replacingOccurrences(of: "新闻", with: "")
        .replacingOccurrences(of: "少儿", with: "")
        .replacingOccurrences(of: "音乐", with: "")
        .replacingOccurrences(of: "套", with: "")
        .replacingOccurrences(of: "台", with: "")
        .trimmingCharacters(in: .whitespacesAndNewlines)
      for (zh, num) in digitMap {
        rest = rest.replacingOccurrences(of: zh, with: num)
      }
      let digits = rest.filter(\.isNumber)
      if !digits.isEmpty {
        return "CCTV-\(digits)\(hasPlus ? "+" : "")"
      }
      if lower.contains("新闻") { return "CCTV-13" }
      if lower.contains("体育赛事") { hasPlus = true; return "CCTV-5+" }
      if lower.contains("体育") { return "CCTV-5" }
      if lower.contains("电影") { return "CCTV-6" }
      if lower.contains("少儿") { return "CCTV-14" }
      if lower.contains("音乐") { return "CCTV-15" }
      if lower.contains("财经") { return "CCTV-2" }
      if lower.contains("综艺") { return "CCTV-3" }
      if lower.contains("综合") { return "CCTV-1" }
    }

    // Match provincial satellite TV aliases (e.g. "湖南台" -> "湖南卫视")
    let cleanedProvince = s
      .replacingOccurrences(of: "电视台", with: "")
      .replacingOccurrences(of: "台", with: "")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    if let mapped = provinceAliases[cleanedProvince] {
      return mapped
    }
    if let mapped = provinceAliases[s] {
      return mapped
    }
    return s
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
      "    personaPrefix: '你是 MacTV 客厅中枢语音与控制助手，运行在 DeepSeek Harness 上。'",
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
    var data = try JSONSerialization.data(withJSONObject: payload, options: [.withoutEscapingSlashes])
    data.append(0x0A)
    return data
  }

  public static func encodeInitialize(id: Int, cwd: String, config: DeepSeekHarnessConfig) throws -> Data {
    var params: [String: Any] = [
      "cwd": cwd,
      "provider": config.provider.rawValue,
      "model": config.effectiveModel,
    ]
    if !config.reasoningEffort.isEmpty, config.provider == .deepseekOfficial {
      params["reasoningEffort"] = config.reasoningEffort
    }
    return try encodeRequest(id: id, method: "initialize", params: params)
  }

  public static func encodeSessionPrompt(id: Int, sessionId: String, text: String, timeZone: String? = TimeZone.current.identifier) throws -> Data {
    var params: [String: Any] = [
      "sessionId": sessionId,
      "contentBlocks": [
        ["type": "text", "text": text]
      ],
    ]
    if let tz = timeZone, !tz.isEmpty {
      params["timeZone"] = tz
    }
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
        let args: String
        if let rawStr = body["arguments"] as? String {
          args = rawStr
        } else if let dict = body["arguments"] as? [String: Any],
                  let d = try? JSONSerialization.data(withJSONObject: dict),
                  let s = String(data: d, encoding: .utf8) {
          args = s
        } else {
          args = ""
        }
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

  public static func displayLabel(forToolName name: String, argumentsJSON: String = "") -> String {
    let args: [String: Any] = {
      guard !argumentsJSON.isEmpty,
            let d = argumentsJSON.data(using: .utf8),
            let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return [:] }
      return obj
    }()

    switch name {
    case "mactv_inspect":
      switch (args["scope"] as? String)?.lowercased() {
      case "channels": return "查询直播频道"
      case "apps": return "查询本机应用"
      case "playback": return "查询播放状态"
      case "items": return "查看当前列表"
      default: return "查看状态"
      }

    case "mactv_navigate":
      if let panel = (args["panel"] as? String)?.lowercased() {
        let panelNames = ["wifi": "Wi-Fi 设置", "bluetooth": "蓝牙设置", "accounts": "账号管理", "phone": "手机配对", "plugins": "插件管理", "assistant": "助手设置"]
        if let label = panelNames[panel] { return "打开\(label)" }
      }
      if let dest = (args["destination"] as? String)?.lowercased() {
        let destNames = [
          "home": "首页", "library": "影片库", "bilibili": "哔哩哔哩", "quark": "夸克网盘",
          "apps": "应用", "settings": "设置", "iptv": "电视直播", "youtube": "YouTube",
          "netease": "网易云音乐", "moonlight": "Moonlight", "retroarch": "RetroArch",
          "photos": "相册", "music": "音乐",
        ]
        if let label = destNames[dest] { return "打开\(label)" }
      }
      if let act = (args["action"] as? String)?.lowercased() {
        switch act {
        case "back": return "返回上一级"
        case "refresh": return "刷新页面"
        case "sidebar_open": return "展开侧边栏"
        case "sidebar_close": return "收起侧边栏"
        case "fullscreen_toggle": return "切换全屏"
        default: break
        }
      }
      return "页面导航"

    case "mactv_content":
      switch (args["action"] as? String)?.lowercased() {
      case "search":
        if let q = args["query"] as? String, !q.isEmpty { return "搜索「\(q.prefix(12))」" }
        return "搜索内容"
      case "play_channel":
        if let ch = args["query"] as? String, !ch.isEmpty { return "切换 \(ch.prefix(14))" }
        return "切换直播频道"
      case "launch_app":
        if let app = args["query"] as? String, !app.isEmpty { return "启动 \(app.prefix(14))" }
        return "启动应用"
      case "play_item": return "打开内容"
      default: return "内容操作"
      }

    case "mactv_playback":
      switch (args["action"] as? String)?.lowercased() {
      case "play": return "继续播放"
      case "pause": return "暂停播放"
      case "toggle": return "播放/暂停"
      case "stop": return "停止播放"
      case "seek_by", "seek_to": return "调整进度"
      case "rate": return "调整倍速"
      case "episode":
        switch (args["direction"] as? String)?.lowercased() {
        case "next": return "下一集"
        case "previous": return "上一集"
        default: return "切换选集"
        }
      case "quality": return "切换清晰度"
      case "audio_track": return "切换音轨"
      case "subtitle": return "切换字幕"
      default: return "播放控制"
      }

    case "mactv_audio":
      switch (args["action"] as? String)?.lowercased() {
      case "up": return "调大音量"
      case "down": return "调小音量"
      case "mute": return "静音"
      case "unmute": return "取消静音"
      case "toggle_mute": return "切换静音"
      case "set":
        if let pct = (args["percent"] as? NSNumber)?.intValue { return "音量调至 \(pct)%" }
        return "调节音量"
      default: return "调节音量"
      }

    case "mactv_settings":
      switch (args["action"] as? String)?.lowercased() {
      case "appearance": return "切换外观"
      case "loudness": return "响度均衡"
      case "scan_library": return "扫描影片库"
      default: return "系统设置"
      }

    default:
      return name
    }
  }
}
