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

  @Test("VoiceEndpointDetector never cuts off mid-sentence while user is speaking and commits cleanly on remote release")
  func voiceEndpointDetectorNeverCutsOffMidSentence() {
    var det = VoiceEndpointDetector(startedAt: 100.0)

    // User presses Xiaomi remote mic and starts speaking ("你帮...")
    det.recordAudioFrame(rms: 0.08, peak: 0.35, at: 100.5)
    det.recordTranscriptChange(at: 101.2) // partial "你帮" arrives

    // User keeps speaking continuously for 3.5 seconds while on-device ASR hasn't updated partial yet!
    for step in 1...15 {
      let t = 101.2 + Double(step) * 0.25
      det.recordAudioFrame(rms: 0.06, peak: 0.28, at: t)
      #expect(det.evaluate(at: t) == .keepListening)
    }

    // User pauses 1.2s mid-sentence while still holding remote mic (ambient room noise rms=0.002, non-zero!)
    for step in 1...6 {
      let t = 105.0 + Double(step) * 0.2
      det.recordAudioFrame(rms: 0.002, peak: 0.01, at: t)
      #expect(det.evaluate(at: t) == .keepListening)
    }

    // User finishes sentence and releases remote button -> MiRemoteV 2ch drops to pure digital zero!
    det.recordTranscriptChange(at: 106.4)
    det.recordAudioFrame(rms: 0.0, peak: 0.0, at: 106.5)
    #expect(det.evaluate(at: 106.8) == .keepListening) // < 0.65s
    #expect(det.evaluate(at: 107.2) == .commit(reason: "remote-stream-ended"))
  }

  @Test("VoiceEndpointDetector commits cleanly on always-on mic after true acoustic silence")
  func voiceEndpointDetectorAlwaysOnMicAcousticSilence() {
    var det = VoiceEndpointDetector(startedAt: 200.0)
    det.recordAudioFrame(rms: 0.09, peak: 0.40, at: 200.5)
    det.recordTranscriptChange(at: 201.0)

    // Always-on mic has ambient background hum (rms=0.003, non-zero) — user stopped speaking at 201.0
    det.recordAudioFrame(rms: 0.003, peak: 0.012, at: 202.0)
    #expect(det.evaluate(at: 202.5) == .keepListening) // only 1.5s quiet (< 2.2s)
    det.recordAudioFrame(rms: 0.003, peak: 0.012, at: 203.3)
    #expect(det.evaluate(at: 203.3) == .commit(reason: "acoustic-silence"))
  }
}
