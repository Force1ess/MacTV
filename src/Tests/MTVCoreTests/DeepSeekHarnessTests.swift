import Foundation
import MTVCore
import Testing

@Suite("DeepSeek Harness Core")
struct DeepSeekHarnessTests {
  @Test("Patch YAML disables shell/fs tools and never leaks secrets")
  func patchYAMLSecurityInvariants() {
    let config = DeepSeekHarnessConfig(provider: .deepseekOfficial, model: "deepseek-flash", baseURL: "")
    let yaml = DeepSeekHarnessPatchBuilder.buildPatchYAML(
      pluginPath: "/tmp/mactv-test/mactv-control-plugin.mjs",
      config: config
    )
    #expect(yaml.contains("- id: persistent-bash\n  disabled: true"))
    #expect(yaml.contains("- id: persistent-pwsh\n  disabled: true"))
    #expect(yaml.contains("- id: tool-fs\n  disabled: true"))
    #expect(yaml.contains("id: mactv-control"))
    #expect(!yaml.contains("sk-"))
    #expect(!yaml.contains("dsh-llm-pi-ai"))
  }

  @Test("OpenAI-compatible config mounts dsh-llm-pi-ai without embedding key")
  func patchYAMLOpenAICompatible() {
    let config = DeepSeekHarnessConfig(
      provider: .openaiCompatible,
      model: "deepseek-chat",
      baseURL: "https://example.com/v1"
    )
    let yaml = DeepSeekHarnessPatchBuilder.buildPatchYAML(pluginPath: "/tmp/plugin.mjs", config: config)
    #expect(yaml.contains("@deepseek-ai/dsh-llm-pi-ai"))
    #expect(yaml.contains("apiKeyEnv: 'MACTV_CUSTOM_LLM_API_KEY'"))
    #expect(yaml.contains("baseURL: 'https://example.com/v1'"))
    #expect(yaml.contains("id: 'deepseek-chat'"))
  }

  @Test("JSON-RPC encoding and wire event parsing")
  func jsonRPCRoundTrip() throws {
    let cfg = DeepSeekHarnessConfig(provider: .deepseekOfficial, model: "deepseek-flash", reasoningEffort: "off")
    let initData = try DeepSeekJSONRPCProtocol.encodeInitialize(id: 1, cwd: "/tmp/dsh", config: cfg)
    let initLine = try #require(String(data: initData, encoding: .utf8))
    #expect(initLine.hasSuffix("\n"))
    #expect(initLine.contains("\"method\":\"initialize\""))
    #expect(initLine.contains("\"provider\":\"deepseek-official\""))
    #expect(initLine.contains("\"model\":\"deepseek-flash\""))

    let promptData = try DeepSeekJSONRPCProtocol.encodeSessionPrompt(id: 2, sessionId: "s1", text: "切到下一集")
    let promptLine = try #require(String(data: promptData, encoding: .utf8))
    #expect(promptLine.contains("\"method\":\"session/prompt\""))
    #expect(promptLine.contains("\"contentBlocks\""))

    let respEv = DeepSeekJSONRPCProtocol.parseLine(#"{"jsonrpc":"2.0","id":1,"result":{"serverInfo":{"name":"dsh","version":"0.4"}}}"#)
    #expect(respEv == .response(id: 1, result: ["serverName": "dsh", "serverVersion": "0.4"], errorMessage: nil))

    let toolEv = DeepSeekJSONRPCProtocol.parseLine(#"{"jsonrpc":"2.0","method":"session.event","params":{"sessionId":"s1","event":{"type":"tool/call","data":{"callId":"c1","name":"mactv_playback","arguments":"{\"action\":\"episode\",\"direction\":\"next\"}"}}}}"#)
    if case let .toolCall(sid, cid, name, args) = toolEv {
      #expect(sid == "s1")
      #expect(cid == "c1")
      #expect(name == "mactv_playback")
      #expect(DeepSeekJSONRPCProtocol.displayLabel(forToolName: name, argumentsJSON: args) == "下一集")
    } else {
      Issue.record("Expected toolCall event")
    }

    let msgEv = DeepSeekJSONRPCProtocol.parseLine(#"{"jsonrpc":"2.0","method":"session.event","params":{"sessionId":"s1","event":{"type":"assistant/message","data":{"message":{"content":[{"type":"text","text":"已为你切到下一集"}]}}}}}"#)
    #expect(msgEv == .assistantMessage(sessionId: "s1", text: "已为你切到下一集"))
  }

  @Test("Context-sensitive voice key routing strictly separates dictation vs assistant")
  func voiceTriggerRoutingTruthTable() {
    // 1. Text input open + Fn + macOS handles Fn dictation natively -> defer to macOS dictation (NO assistant hijack!)
    #expect(
      VoiceTriggerRouter.route(keyboardVisible: true, keyboardSecret: false, loginPresented: false, isFnKey: true, macOSHandlesFnDictationNatively: true)
      == .deferToSystemDictation
    )
    // 2. Text input open + custom non-Fn binding -> trigger app dictation (NO assistant hijack!)
    #expect(
      VoiceTriggerRouter.route(keyboardVisible: true, keyboardSecret: false, loginPresented: false, isFnKey: false, macOSHandlesFnDictationNatively: true)
      == .triggerAppDictation
    )
    // 3. Secret password input open -> ignore completely
    #expect(
      VoiceTriggerRouter.route(keyboardVisible: true, keyboardSecret: true, loginPresented: false, isFnKey: true, macOSHandlesFnDictationNatively: true)
      == .ignore
    )
    // 4. NO text input open + Fn (even when macOS handles Fn dictation natively!) -> summon AI Voice Assistant!
    #expect(
      VoiceTriggerRouter.route(keyboardVisible: false, keyboardSecret: false, loginPresented: false, isFnKey: true, macOSHandlesFnDictationNatively: true)
      == .triggerVoiceAssistant
    )
    // 5. NO text input open + custom voice key -> summon AI Voice Assistant!
    #expect(
      VoiceTriggerRouter.route(keyboardVisible: false, keyboardSecret: false, loginPresented: false, isFnKey: false, macOSHandlesFnDictationNatively: false)
      == .triggerVoiceAssistant
    )
    // 6. Login sheet active -> ignore
    #expect(
      VoiceTriggerRouter.route(keyboardVisible: false, keyboardSecret: false, loginPresented: true, isFnKey: true, macOSHandlesFnDictationNatively: true)
      == .ignore
    )
  }

  @Test("Chinese TV channel alias normalizer handles spoken IPTV phrasing")
  func channelAliasNormalization() {
    #expect(ChannelAliasNormalizer.normalize("中央一台") == "CCTV-1")
    #expect(ChannelAliasNormalizer.normalize("看央视五套") == "CCTV-5")
    #expect(ChannelAliasNormalizer.normalize("切到中央五加") == "CCTV-5+")
    #expect(ChannelAliasNormalizer.normalize("央视新闻") == "CCTV-13")
    #expect(ChannelAliasNormalizer.normalize("央视电影") == "CCTV-6")
    #expect(ChannelAliasNormalizer.normalize("芒果台") == "湖南卫视")
    #expect(ChannelAliasNormalizer.normalize("打开东方台") == "东方卫视")
    #expect(ChannelAliasNormalizer.normalize("CCTV-1") == "CCTV-1")
  }

  @Test("Orthogonal 6-tool contextual display labels")
  func orthogonalToolDisplayLabels() {
    #expect(DeepSeekJSONRPCProtocol.displayLabel(forToolName: "mactv_inspect", argumentsJSON: #"{"scope":"channels"}"#) == "查询直播频道")
    #expect(DeepSeekJSONRPCProtocol.displayLabel(forToolName: "mactv_navigate", argumentsJSON: #"{"destination":"bilibili","feed":"popular"}"#) == "打开哔哩哔哩")
    #expect(DeepSeekJSONRPCProtocol.displayLabel(forToolName: "mactv_navigate", argumentsJSON: #"{"panel":"wifi"}"#) == "打开Wi-Fi 设置")
    #expect(DeepSeekJSONRPCProtocol.displayLabel(forToolName: "mactv_content", argumentsJSON: #"{"action":"play_channel","query":"CCTV-1"}"#) == "切换 CCTV-1")
    #expect(DeepSeekJSONRPCProtocol.displayLabel(forToolName: "mactv_audio", argumentsJSON: #"{"action":"set","percent":60}"#) == "音量调至 60%")
    #expect(DeepSeekJSONRPCProtocol.displayLabel(forToolName: "mactv_settings", argumentsJSON: #"{"action":"loudness","enabled":true}"#) == "响度均衡")
  }
}
