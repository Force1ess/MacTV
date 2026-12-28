import Foundation
import Testing
@testable import MTVCore

@Suite("DeepSeekHarnessCore")
struct DeepSeekHarnessTests {
  @Test("Patch YAML disables shell/fs tools and mounts mactv-control without leaking secrets")
  func patchYAMLSecurityAndStructure() {
    let cfg = DeepSeekHarnessConfig(provider: .deepseekOfficial, model: "deepseek-flash")
    let yaml = DeepSeekHarnessPatchBuilder.buildPatchYAML(pluginPath: "/tmp/mactv-control-plugin.mjs", config: cfg)
    #expect(yaml.contains("- id: persistent-bash\n  disabled: true"))
    #expect(yaml.contains("- id: persistent-pwsh\n  disabled: true"))
    #expect(yaml.contains("- id: tool-fs\n  disabled: true"))
    #expect(yaml.contains("- id: mactv-control"))
    #expect(yaml.contains("'/tmp/mactv-control-plugin.mjs'"))
    #expect(!yaml.contains("llm-mactv-custom"))
    #expect(!yaml.contains("sk-"))
  }

  @Test("Patch YAML adds dsh-llm-pi-ai route when OpenAI-compatible provider is selected")
  func patchYAMLOpenAICompatible() {
    let cfg = DeepSeekHarnessConfig(
      provider: .openaiCompatible,
      model: "deepseek-chat",
      baseURL: "https://api.deepseek.com/v1"
    )
    let yaml = DeepSeekHarnessPatchBuilder.buildPatchYAML(pluginPath: "/tmp/plugin.mjs", config: cfg)
    #expect(yaml.contains("@deepseek-ai/dsh-llm-pi-ai"))
    #expect(yaml.contains("custom-openai:"))
    #expect(yaml.contains("MACTV_CUSTOM_LLM_API_KEY"))
    #expect(yaml.contains("'https://api.deepseek.com/v1'"))
    #expect(yaml.contains("'deepseek-chat'"))
  }

  @Test("JSON-RPC encoder frames newline-delimited initialize and session/prompt payloads")
  func jsonRPCEncoding() throws {
    let cfg = DeepSeekHarnessConfig(provider: .deepseekOfficial, model: "deepseek-flash", reasoningEffort: "off")
    let initData = try DeepSeekJSONRPCProtocol.encodeInitialize(id: 1, cwd: "/tmp/dsh", config: cfg)
    #expect(initData.last == 0x0A)
    let initObj = try #require(JSONSerialization.jsonObject(with: initData) as? [String: Any])
    #expect(initObj["jsonrpc"] as? String == "2.0")
    #expect(initObj["id"] as? Int == 1)
    #expect(initObj["method"] as? String == "initialize")
    let params = try #require(initObj["params"] as? [String: Any])
    #expect(params["provider"] as? String == "deepseek-official")
    #expect(params["model"] as? String == "deepseek-flash")

    let promptData = try DeepSeekJSONRPCProtocol.encodeSessionPrompt(id: 2, sessionId: "s-1", text: "切到下一集")
    let promptObj = try #require(JSONSerialization.jsonObject(with: promptData) as? [String: Any])
    #expect(promptObj["method"] as? String == "session/prompt")
  }

  @Test("JSON-RPC parser decodes responses, tool calls, tool results, assistant messages, and status")
  func jsonRPCParsing() {
    let respLine = #"{"jsonrpc":"2.0","id":1,"result":{"serverInfo":{"name":"deepseek-harness-sdk-runtime","version":"0.0.1"}}}"#
    if case let .response(id, result, err) = DeepSeekJSONRPCProtocol.parseLine(respLine) {
      #expect(id == 1)
      #expect(result["serverName"] == "deepseek-harness-sdk-runtime")
      #expect(err == nil)
    } else {
      Issue.record("Expected response event")
    }

    let callLine = #"{"jsonrpc":"2.0","method":"session.event","params":{"sessionId":"s1","event":{"type":"tool/call","data":{"callId":"c1","name":"mactv_episode_control","arguments":"{\"action\":\"next\"}"}}}}"#
    if case let .toolCall(sid, cid, name, args) = DeepSeekJSONRPCProtocol.parseLine(callLine) {
      #expect(sid == "s1")
      #expect(cid == "c1")
      #expect(name == "mactv_episode_control")
      #expect(args.contains("next"))
    } else {
      Issue.record("Expected toolCall event")
    }

    let msgLine = #"{"jsonrpc":"2.0","method":"session.event","params":{"sessionId":"s1","event":{"type":"assistant/message","data":{"message":{"role":"assistant","content":[{"type":"text","text":"已切换到下一集。"}]}}}}}"#
    if case let .assistantMessage(sid, text) = DeepSeekJSONRPCProtocol.parseLine(msgLine) {
      #expect(sid == "s1")
      #expect(text == "已切换到下一集。")
    } else {
      Issue.record("Expected assistantMessage event")
    }

    let statusLine = #"{"jsonrpc":"2.0","method":"session.status","params":{"sessionId":"s1","status":"idle"}}"#
    #expect(DeepSeekJSONRPCProtocol.parseLine(statusLine) == .sessionStatus(sessionId: "s1", status: "idle"))
  }
}
