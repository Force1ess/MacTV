import AppKit
import Foundation
import MTVCore
import SwiftUI

struct DeepSeekToolCallTrace: Identifiable, Equatable {
  let id: String
  let name: String
  let label: String
  var completed: Bool
  var isError: Bool
}

struct DeepSeekAssistantTurn: Identifiable, Equatable {
  let id: UUID
  let userText: String
  var tools: [DeepSeekToolCallTrace]
  var replyText: String
  var isFinished: Bool
  var errorText: String?

  init(id: UUID = UUID(), userText: String, tools: [DeepSeekToolCallTrace] = [], replyText: String = "", isFinished: Bool = false, errorText: String? = nil) {
    self.id = id
    self.userText = userText
    self.tools = tools
    self.replyText = replyText
    self.isFinished = isFinished
    self.errorText = errorText
  }
}

/// Manages the embedded official DeepSeek Harness (`@deepseek-ai/dsh --profile sdk-minimal`)
/// child process, stdio JSON-RPC 2.0 session, secure API key storage, and TV assistant UI state.
@MainActor final class DeepSeekHarnessController: ObservableObject {
  static let configKey = "mtv.deepseek.harness.config.v1"
  static let credentialService = "local.mtv.preview.deepseek-harness"
  static let credentialAccount = "api-key"

  @Published var isOverlayPresented = false
  @Published var isSettingsPresented = false
  @Published var settingsSelection = 0
  @Published var overlayQuickSelection = -1 // -1 = input bar, >= 0 = quick command chips

  @Published var config: DeepSeekHarnessConfig
  @Published private(set) var hasAPIKey = false
  @Published private(set) var runtimeState = "idle" // idle, starting, ready, running, error, missing-runtime
  @Published private(set) var runtimeServerInfo = ""
  @Published private(set) var statusMessage = ""
  @Published private(set) var turns: [DeepSeekAssistantTurn] = []
  @Published var draftText = ""

  let quickCommands: [String] = [
    "下一集",
    "打开电视直播",
    "切到哔哩哔哩",
    "切到 YouTube",
    "调大音量",
  ]

  private weak var model: AppModel?
  private let bridge = MacTVHarnessBridge()
  private let credentials = LocalCredentialStore(service: DeepSeekHarnessController.credentialService)
  private var process: Process?
  private var stdinHandle: FileHandle?
  private var stdoutTask: Task<Void, Never>?
  private var stderrTask: Task<Void, Never>?
  private var nextRPCID = 1
  private var pendingRPC: [Int: CheckedContinuation<[String: String], Error>] = [:]
  private var sessionID = "mactv-\(UUID().uuidString.prefix(8))"
  private var isInitialized = false
  private var lastStderrTail = ""

  init() {
    if !CommandLine.arguments.contains("--ui-smoke"),
       let data = UserDefaults.standard.data(forKey: Self.configKey),
       let decoded = try? JSONDecoder().decode(DeepSeekHarnessConfig.self, from: data) {
      self.config = decoded
    } else {
      self.config = DeepSeekHarnessConfig()
    }
    self.hasAPIKey = (try? loadAPIKey()) != nil
  }

  func attach(model: AppModel) {
    self.model = model
    if !CommandLine.arguments.contains("--ui-smoke") {
      Task { [weak self] in
        await self?.ensureRuntimeStarted(silent: true)
      }
    }
  }

  // MARK: - Paths & Runtime Discovery

  static var supportRoot: URL {
    FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Library/Application Support/MTV/DeepSeekHarness", isDirectory: true)
  }

  static var runtimeDirectory: URL { supportRoot.appendingPathComponent("runtime", isDirectory: true) }
  static var dshHomeDirectory: URL { supportRoot.appendingPathComponent("dsh-home", isDirectory: true) }
  static var patchFileURL: URL { supportRoot.appendingPathComponent("mactv-patch.yml") }
  static var runtimePluginURL: URL { runtimeDirectory.appendingPathComponent("mactv-control-plugin.mjs") }

  private static func resolveNodeExecutable() -> String? {
    let candidates = [
      supportRoot.appendingPathComponent("node").path,
      "/opt/homebrew/bin/node",
      "/usr/local/bin/node",
      FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/node").path,
    ]
    return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
  }

  private static func resolveDSHBinPath() -> String? {
    let candidate = runtimeDirectory.appendingPathComponent("node_modules/@deepseek-ai/dsh/lib/bin.js").path
    return FileManager.default.fileExists(atPath: candidate) ? candidate : nil
  }

  private static func resolveSourcePluginPath() -> String? {
    if let bundled = Bundle.main.resourceURL?.appendingPathComponent("DeepSeekHarness/mactv-control-plugin.mjs").path,
       FileManager.default.fileExists(atPath: bundled) {
      return bundled
    }
    let cwdCandidate = FileManager.default.currentDirectoryPath + "/resources/deepseek-harness/mactv-control-plugin.mjs"
    if FileManager.default.fileExists(atPath: cwdCandidate) { return cwdCandidate }
    if FileManager.default.fileExists(atPath: runtimePluginURL.path) { return runtimePluginURL.path }
    return nil
  }

  var isRuntimeInstalled: Bool {
    Self.resolveNodeExecutable() != nil && Self.resolveDSHBinPath() != nil
  }

  var bridgePort: UInt16 { bridge.port }

  // MARK: - Config & Credential Storage (0600, never logged or written to YAML)

  func saveConfig(_ updated: DeepSeekHarnessConfig) {
    config = updated
    if !CommandLine.arguments.contains("--ui-smoke"),
       let data = try? JSONEncoder().encode(updated) {
      UserDefaults.standard.set(data, forKey: Self.configKey)
    }
    Task { [weak self] in
      await self?.restartRuntime()
    }
  }

  func loadAPIKey() throws -> String? {
    if let envKey = ProcessInfo.processInfo.environment["DEEPSEEK_API_KEY"]?.trimmingCharacters(in: .whitespacesAndNewlines),
       !envKey.isEmpty {
      return envKey
    }
    guard let data = try credentials.load(account: Self.credentialAccount) else { return nil }
    let key = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    return key.isEmpty ? nil : key
  }

  func saveAPIKey(_ raw: String) {
    let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    do {
      if clean.isEmpty {
        try credentials.remove(account: Self.credentialAccount)
        hasAPIKey = false
        statusMessage = L("已清除 API Key")
      } else {
        try credentials.save(Data(clean.utf8), account: Self.credentialAccount)
        hasAPIKey = true
        statusMessage = L("已安全保存 API Key，正在重启助手引擎…")
      }
      Task { [weak self] in
        await self?.restartRuntime()
      }
    } catch {
      statusMessage = L("保存凭据失败：\(error.localizedDescription)")
    }
  }

  // MARK: - Overlay & Settings Presentation

  func openOverlay() {
    isSettingsPresented = false
    isOverlayPresented = true
    overlayQuickSelection = -1
    Task { [weak self] in
      await self?.ensureRuntimeStarted(silent: false)
    }
  }

  func closeOverlay() {
    isOverlayPresented = false
  }

  func openSettings() {
    isOverlayPresented = false
    settingsSelection = 0
    isSettingsPresented = true
  }

  func closeSettings() {
    isSettingsPresented = false
  }

  func resetSession() {
    sessionID = "mactv-\(UUID().uuidString.prefix(8))"
    turns = []
    statusMessage = L("已重置对话上下文")
  }

  // MARK: - Runtime Lifecycle

  func ensureRuntimeStarted(silent: Bool = false) async {
    if isInitialized, let proc = process, proc.isRunning {
      if runtimeState != "running" { runtimeState = "ready" }
      return
    }
    guard let model else { return }
    guard let nodePath = Self.resolveNodeExecutable(),
          let dshPath = Self.resolveDSHBinPath() else {
      runtimeState = "missing-runtime"
      if !silent { statusMessage = L("未检测到 DeepSeek Harness 运行时") }
      return
    }

    runtimeState = "starting"
    if !silent { statusMessage = L("正在启动 DeepSeek Harness 引擎…") }

    do {
      try FileManager.default.createDirectory(at: Self.dshHomeDirectory, withIntermediateDirectories: true)
      if let srcPlugin = Self.resolveSourcePluginPath(), srcPlugin != Self.runtimePluginURL.path {
        try? FileManager.default.removeItem(at: Self.runtimePluginURL)
        try FileManager.default.copyItem(atPath: srcPlugin, toPath: Self.runtimePluginURL.path)
      }
      let yaml = DeepSeekHarnessPatchBuilder.buildPatchYAML(
        pluginPath: Self.runtimePluginURL.path,
        config: config
      )
      try yaml.write(to: Self.patchFileURL, atomically: true, encoding: .utf8)

      _ = try await bridge.start(model: model)

      let proc = Process()
      proc.executableURL = URL(fileURLWithPath: nodePath)
      proc.arguments = [
        dshPath,
        "--profile", "sdk-minimal",
        "--patch", Self.patchFileURL.path,
      ]
      proc.currentDirectoryURL = Self.dshHomeDirectory

      var env = ProcessInfo.processInfo.environment
      env["DSH_HOME"] = Self.dshHomeDirectory.path
      env["MACTV_BRIDGE_URL"] = bridge.baseURLString
      env["MACTV_BRIDGE_TOKEN"] = bridge.authToken
      if let apiKey = try? loadAPIKey(), !apiKey.isEmpty {
        if config.provider == .openaiCompatible {
          env["MACTV_CUSTOM_LLM_API_KEY"] = apiKey
        } else {
          env["DEEPSEEK_API_KEY"] = apiKey
        }
      }
      if config.provider == .deepseekOfficial,
         !config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
         let url = config.normalizedBaseURL {
        env["DEEPSEEK_BASE_URL"] = url.absoluteString
      }
      proc.environment = env

      let inPipe = Pipe()
      let outPipe = Pipe()
      let errPipe = Pipe()
      proc.standardInput = inPipe
      proc.standardOutput = outPipe
      proc.standardError = errPipe

      try proc.run()
      self.process = proc
      self.stdinHandle = inPipe.fileHandleForWriting
      self.lastStderrTail = ""
      startStreamReaders(stdout: outPipe.fileHandleForReading, stderr: errPipe.fileHandleForReading, proc: proc)

      let initID = allocateRPCID()
      let initData = try DeepSeekJSONRPCProtocol.encodeInitialize(
        id: initID,
        cwd: Self.dshHomeDirectory.path,
        config: config
      )
      let initResult = try await sendRPC(id: initID, payload: initData, timeoutSeconds: 15)
      isInitialized = true
      let name = initResult["serverName"] ?? "deepseek-harness"
      let ver = initResult["serverVersion"] ?? ""
      runtimeServerInfo = ver.isEmpty ? name : "\(name) \(ver)"
      runtimeState = "ready"
      statusMessage = hasAPIKey ? L("DeepSeek Harness 已就绪") : L("请在设置中填入 API Key 后使用")
    } catch {
      runtimeState = "error"
      let detail = lastStderrTail.isEmpty ? error.localizedDescription : lastStderrTail
      statusMessage = L("启动失败：\(detail.prefix(160))")
      shutdownSync()
    }
  }

  func restartRuntime() async {
    shutdownSync()
    await ensureRuntimeStarted(silent: false)
  }

  func shutdownSync() {
    isInitialized = false
    stdoutTask?.cancel(); stdoutTask = nil
    stderrTask?.cancel(); stderrTask = nil
    if let handle = stdinHandle, let data = try? DeepSeekJSONRPCProtocol.encodeShutdown(id: allocateRPCID()) {
      try? handle.write(contentsOf: data)
    }
    try? stdinHandle?.close()
    stdinHandle = nil
    if let proc = process, proc.isRunning {
      proc.terminate()
    }
    process = nil
    let pending = pendingRPC
    pendingRPC.removeAll()
    for (_, cont) in pending {
      cont.resume(throwing: MTVError.message("DeepSeek Harness 已重启"))
    }
  }

  // MARK: - Sending User Prompts

  func submitCommand(_ rawText: String) {
    let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return }
    draftText = ""
    Task { [weak self] in
      await self?.runPrompt(text)
    }
  }

  /// Sends a natural-language instruction through DeepSeek Harness and returns the final assistant reply.
  @discardableResult
  func runPrompt(_ text: String) async -> (ok: Bool, reply: String, tools: [String]) {
    guard hasAPIKey else {
      let msg = L("请先在「设置 → 通用设置 → AI 控制助手」配置 API Key")
      turns.append(DeepSeekAssistantTurn(userText: text, replyText: "", isFinished: true, errorText: msg))
      statusMessage = msg
      return (false, msg, [])
    }

    await ensureRuntimeStarted(silent: false)
    guard isInitialized, process?.isRunning == true else {
      let msg = statusMessage.isEmpty ? L("DeepSeek Harness 未就绪") : statusMessage
      turns.append(DeepSeekAssistantTurn(userText: text, replyText: "", isFinished: true, errorText: msg))
      return (false, msg, [])
    }

    let turn = DeepSeekAssistantTurn(userText: text)
    turns.append(turn)
    if turns.count > 16 { turns.removeFirst(turns.count - 16) }
    runtimeState = "running"
    statusMessage = L("正在理解并执行…")

    do {
      let promptID = allocateRPCID()
      let promptData = try DeepSeekJSONRPCProtocol.encodeSessionPrompt(id: promptID, sessionId: sessionID, text: text)
      _ = try await sendRPC(id: promptID, payload: promptData, timeoutSeconds: 15)

      let waitID = allocateRPCID()
      let waitData = try DeepSeekJSONRPCProtocol.encodeSessionWait(id: waitID, sessionId: sessionID)
      _ = try await sendRPC(id: waitID, payload: waitData, timeoutSeconds: 90)

      if let idx = turns.firstIndex(where: { $0.id == turn.id }) {
        turns[idx].isFinished = true
        let finalReply = turns[idx].replyText.isEmpty ? L("已完成操作") : turns[idx].replyText
        turns[idx].replyText = finalReply
        let usedTools = turns[idx].tools.map(\.label)
        runtimeState = "ready"
        statusMessage = L("已就绪")
        return (true, finalReply, usedTools)
      }
      runtimeState = "ready"
      return (true, L("已完成操作"), [])
    } catch {
      let errMsg = error.localizedDescription
      if let idx = turns.firstIndex(where: { $0.id == turn.id }) {
        turns[idx].isFinished = true
        turns[idx].errorText = errMsg
      }
      runtimeState = "ready"
      statusMessage = errMsg
      return (false, errMsg, [])
    }
  }

  /// Direct local bridge execution helper (for diagnostics & unit/E2E verification).
  func executeBridgeToolDirectly(action: String, arguments: [String: Any]) async -> [String: Any] {
    guard let model else { return ["ok": false, "error": "no model"] }
    return await bridge.executeTool(action: action, args: arguments, model: model)
  }

  // MARK: - JSON-RPC Framing & Stream Readers

  private func allocateRPCID() -> Int {
    let id = nextRPCID
    nextRPCID += 1
    return id
  }

  private func sendRPC(id: Int, payload: Data, timeoutSeconds: Double) async throws -> [String: String] {
    guard let handle = stdinHandle else {
      throw MTVError.message(L("DeepSeek Harness 进程未连接"))
    }
    return try await withCheckedThrowingContinuation { continuation in
      pendingRPC[id] = continuation
      do {
        try handle.write(contentsOf: payload)
      } catch {
        pendingRPC.removeValue(forKey: id)
        continuation.resume(throwing: error)
        return
      }
      Task { @MainActor [weak self] in
        try? await Task.sleep(for: .seconds(timeoutSeconds))
        if let pending = self?.pendingRPC.removeValue(forKey: id) {
          pending.resume(throwing: MTVError.message(L("DeepSeek Harness 响应超时")))
        }
      }
    }
  }

  private func startStreamReaders(stdout: FileHandle, stderr: FileHandle, proc: Process) {
    stdoutTask?.cancel()
    stdoutTask = Task.detached(priority: .userInitiated) { [weak self] in
      var buffer = Data()
      while !Task.isCancelled {
        let chunk = stdout.availableData
        if chunk.isEmpty { break }
        buffer.append(chunk)
        while let nl = buffer.firstIndex(of: 0x0A) {
          let lineData = buffer[..<nl]
          buffer.removeSubrange(...nl)
          let line = String(decoding: lineData, as: UTF8.self)
          await MainActor.run {
            self?.handleStdoutLine(line)
          }
        }
      }
      await MainActor.run {
        guard let self, self.process === proc else { return }
        self.isInitialized = false
        if self.runtimeState == "running" || self.runtimeState == "ready" {
          self.runtimeState = "idle"
        }
        let pending = self.pendingRPC
        self.pendingRPC.removeAll()
        for (_, cont) in pending {
          cont.resume(throwing: MTVError.message(L("DeepSeek Harness 进程意外退出")))
        }
      }
    }

    stderrTask?.cancel()
    stderrTask = Task.detached(priority: .utility) { [weak self] in
      while !Task.isCancelled {
        let chunk = stderr.availableData
        if chunk.isEmpty { break }
        let text = String(decoding: chunk, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty {
          await MainActor.run {
            self?.lastStderrTail = String(text.suffix(300))
          }
        }
      }
    }
  }

  private func handleStdoutLine(_ line: String) {
    switch DeepSeekJSONRPCProtocol.parseLine(line) {
    case let .response(id, result, errorMessage):
      if let cont = pendingRPC.removeValue(forKey: id) {
        if let errorMessage {
          cont.resume(throwing: MTVError.message(errorMessage))
        } else {
          cont.resume(returning: result)
        }
      }
    case let .sessionStatus(sid, status):
      guard sid == sessionID else { return }
      if status == "running" {
        runtimeState = "running"
      } else if status == "idle" && runtimeState == "running" {
        runtimeState = "ready"
      }
    case let .toolCall(sid, callId, name, _):
      guard sid == sessionID, !turns.isEmpty else { return }
      let idx = turns.count - 1
      let trace = DeepSeekToolCallTrace(
        id: callId.isEmpty ? UUID().uuidString : callId,
        name: name,
        label: DeepSeekJSONRPCProtocol.displayLabel(forToolName: name),
        completed: false,
        isError: false
      )
      turns[idx].tools.append(trace)
      statusMessage = L("正在执行：\(trace.label)…")
    case let .toolResult(sid, callId, _, _, isError):
      guard sid == sessionID, !turns.isEmpty else { return }
      let idx = turns.count - 1
      if let tIdx = turns[idx].tools.lastIndex(where: { $0.id == callId || (!$0.completed && callId.isEmpty) }) {
        turns[idx].tools[tIdx].completed = true
        turns[idx].tools[tIdx].isError = isError
      }
    case let .assistantMessage(sid, text):
      guard sid == sessionID, !turns.isEmpty, !text.isEmpty else { return }
      let idx = turns.count - 1
      turns[idx].replyText = text
    case let .turnEnd(sid, _):
      guard sid == sessionID, !turns.isEmpty else { return }
      let idx = turns.count - 1
      turns[idx].isFinished = true
    case .ignored:
      break
    }
  }
}
