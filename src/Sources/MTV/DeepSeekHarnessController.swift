import AppKit
import Combine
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
/// child process, stdio JSON-RPC 2.0 session, secure API key storage, native voice listening
/// with audio ducking, and Apple TV-grade living-room assistant UI state.
@MainActor final class DeepSeekHarnessController: ObservableObject {
  enum PresentationStyle: String, Equatable {
    case voiceCompact
    case interactivePanel
  }

  static let configKey = "mtv.deepseek.harness.config.v1"
  static let credentialService = "local.mtv.preview.deepseek-harness"
  static let credentialAccount = "api-key"

  @Published var isOverlayPresented = false
  @Published var presentationStyle: PresentationStyle = .interactivePanel
  @Published var isSettingsPresented = false
  @Published var settingsSelection = 0
  @Published var overlayQuickSelection = -1 // -2 = settings, -1 = input bar, >= 0 = quick chips

  @Published var config: DeepSeekHarnessConfig
  @Published private(set) var hasAPIKey = false
  @Published private(set) var runtimeState = "idle" // idle, starting, ready, running, error, missing-runtime
  @Published private(set) var runtimeServerInfo = ""
  @Published private(set) var statusMessage = ""
  @Published private(set) var turns: [DeepSeekAssistantTurn] = []
  @Published var draftText = ""
  @Published private(set) var voiceNotice: String?

  let voiceEngine = VoiceSpeechEngine()

  let quickCommands: [String] = [
    "下一集",
    "看 CCTV-1",
    "哔哩哔哩热门",
    "打开 YouTube",
    "调大音量",
  ]

  private weak var model: AppModel?
  private let bridge = MacTVHarnessBridge()
  private let credentials = LocalCredentialStore(service: DeepSeekHarnessController.credentialService)
  private var voiceSubscription: AnyCancellable?
  private var process: Process?
  private var stdinHandle: FileHandle?
  private var stdoutTask: Task<Void, Never>?
  private var stderrTask: Task<Void, Never>?
  private var autoDismissTask: Task<Void, Never>?
  private var nextRPCID = 1
  private var pendingRPC: [Int: CheckedContinuation<[String: String], Error>] = [:]
  private var sessionID = "mactv-\(UUID().uuidString.prefix(8))"
  private var isInitialized = false
  private var lastStderrTail = ""

  // Audio ducking state during active voice listening
  private var duckedOriginalVolume: Float?
  private var userMutatedVolumeInTurn = false

  init() {
    if !CommandLine.arguments.contains("--ui-smoke"),
       let data = UserDefaults.standard.data(forKey: Self.configKey),
       let decoded = try? JSONDecoder().decode(DeepSeekHarnessConfig.self, from: data) {
      self.config = decoded
    } else {
      self.config = DeepSeekHarnessConfig()
    }
    self.hasAPIKey = (try? loadAPIKey()) != nil
    self.voiceSubscription = voiceEngine.objectWillChange.sink { [weak self] _ in
      self?.objectWillChange.send()
    }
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
    let cwdCandidate = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
      .appendingPathComponent("resources/deepseek-harness/mactv-control-plugin.mjs").path
    if FileManager.default.fileExists(atPath: cwdCandidate) { return cwdCandidate }
    return nil
  }

  var isRuntimeInstalled: Bool {
    Self.resolveNodeExecutable() != nil && Self.resolveDSHBinPath() != nil
  }

  var bridgePort: UInt16 { bridge.port }

  // MARK: - Credentials & Config

  func loadAPIKey() throws -> String? {
    guard let data = try credentials.load(account: Self.credentialAccount),
          let value = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
          !value.isEmpty else {
      return nil
    }
    return value
  }

  func saveAPIKey(_ raw: String) {
    let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    do {
      if cleaned.isEmpty {
        try credentials.remove(account: Self.credentialAccount)
        hasAPIKey = false
      } else {
        try credentials.save(Data(cleaned.utf8), account: Self.credentialAccount)
        hasAPIKey = true
      }
      Task { [weak self] in
        await self?.restartRuntime()
      }
    } catch {
      statusMessage = error.localizedDescription
    }
  }

  func saveConfig(_ next: DeepSeekHarnessConfig) {
    config = next
    if let data = try? JSONEncoder().encode(next) {
      UserDefaults.standard.set(data, forKey: Self.configKey)
    }
    Task { [weak self] in
      await self?.restartRuntime()
    }
  }

  func resetSession() {
    turns.removeAll()
    voiceNotice = nil
    sessionID = "mactv-\(UUID().uuidString.prefix(8))"
    statusMessage = L("已开启新对话")
  }

  // MARK: - UI Navigation & Voice Summon

  func openOverlay(style: PresentationStyle = .interactivePanel) {
    cancelAutoDismiss()
    voiceNotice = nil
    isSettingsPresented = false
    presentationStyle = style
    isOverlayPresented = true
    overlayQuickSelection = -1
    if !isInitialized && runtimeState != "starting" {
      Task { [weak self] in
        await self?.ensureRuntimeStarted(silent: false)
      }
    }
  }

  func expandToInteractivePanel() {
    cancelAutoDismiss()
    if presentationStyle != .interactivePanel {
      presentationStyle = .interactivePanel
      overlayQuickSelection = -1
    }
  }

  func closeOverlay() {
    cancelAutoDismiss()
    if voiceEngine.isListening {
      voiceEngine.cancel()
    }
    restoreDuckedVolumeIfNeeded()
    voiceNotice = nil
    isOverlayPresented = false
  }

  func openSettings() {
    cancelAutoDismiss()
    if voiceEngine.isListening {
      voiceEngine.cancel()
      restoreDuckedVolumeIfNeeded()
    }
    isOverlayPresented = false
    settingsSelection = 0
    isSettingsPresented = true
  }

  func closeSettings() {
    isSettingsPresented = false
  }

  /// Called when the remote microphone button is pressed while NO text input box is open.
  /// - If not listening: opens compact floating assistant and starts listening immediately.
  /// - If already listening: stops listening and immediately dispatches recognized speech.
  func handleRemoteVoiceKeyPressed() {
    cancelAutoDismiss()
    if voiceEngine.isListening {
      voiceEngine.stopAndCommit()
      return
    }
    if runtimeState == "running" {
      // Keep visible while executing; don't clobber an active turn
      isOverlayPresented = true
      return
    }
    if !isOverlayPresented {
      openOverlay(style: .voiceCompact)
    }
    startVoiceListening()
  }

  func startVoiceListening() {
    cancelAutoDismiss()
    voiceNotice = nil
    guard hasAPIKey else {
      presentationStyle = .interactivePanel
      isOverlayPresented = true
      voiceNotice = L("请先在「设置 → 通用设置 → AI 控制助手」填入 API Key")
      return
    }
    duckVolumeForListening()
    voiceEngine.startLiveCapture(
      mode: .assistant,
      onPartial: { [weak self] _ in
        self?.voiceNotice = nil
      },
      onFinal: { [weak self] transcript in
        guard let self else { return }
        self.restoreDuckedVolumeIfNeeded()
        let cleaned = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else {
          if self.presentationStyle == .voiceCompact { self.closeOverlay() }
          return
        }
        self.submitCommand(cleaned, autoDismissOnSuccess: self.presentationStyle == .voiceCompact)
      },
      onError: { [weak self] message in
        guard let self else { return }
        self.restoreDuckedVolumeIfNeeded()
        self.voiceNotice = message
        self.scheduleAutoDismiss(afterSeconds: 3.5)
      }
    )
  }

  func markUserMutatedVolume() {
    userMutatedVolumeInTurn = true
    duckedOriginalVolume = nil
  }

  private func duckVolumeForListening() {
    guard let model, model.playbackPresented, !model.paused else { return }
    let current = model.playbackVolume
    guard current > 0.18 else { return }
    if duckedOriginalVolume == nil {
      duckedOriginalVolume = current
      let ducked = max(0.12, current * 0.22)
      model.setPlaybackVolume(ducked)
    }
  }

  private func restoreDuckedVolumeIfNeeded() {
    guard let saved = duckedOriginalVolume else { return }
    duckedOriginalVolume = nil
    if !userMutatedVolumeInTurn {
      model?.setPlaybackVolume(saved)
    }
  }

  private func cancelAutoDismiss() {
    autoDismissTask?.cancel()
    autoDismissTask = nil
  }

  private func scheduleAutoDismiss(afterSeconds seconds: Double) {
    cancelAutoDismiss()
    autoDismissTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .seconds(seconds))
      guard let self, !Task.isCancelled else { return }
      guard self.isOverlayPresented,
            !self.voiceEngine.isListening,
            self.runtimeState != "running",
            self.presentationStyle == .voiceCompact else { return }
      self.closeOverlay()
    }
  }

  func handleOverlayNavigation(_ action: InputAction) {
    guard let model else { return }
    cancelAutoDismiss()
    switch action {
    case .back:
      if voiceEngine.isListening {
        voiceEngine.cancel()
        restoreDuckedVolumeIfNeeded()
        closeOverlay()
      } else {
        closeOverlay()
      }
    case .up:
      expandToInteractivePanel()
      if overlayQuickSelection >= 0 {
        overlayQuickSelection = -1
      } else if overlayQuickSelection == -1 {
        overlayQuickSelection = -2
      }
    case .down:
      expandToInteractivePanel()
      if overlayQuickSelection == -2 {
        overlayQuickSelection = -1
      } else if overlayQuickSelection == -1 {
        overlayQuickSelection = 0
      }
    case .left:
      expandToInteractivePanel()
      if overlayQuickSelection > 0 {
        overlayQuickSelection -= 1
      }
    case .right:
      expandToInteractivePanel()
      if overlayQuickSelection >= 0 && overlayQuickSelection < quickCommands.count - 1 {
        overlayQuickSelection += 1
      }
    case .select:
      if voiceEngine.isListening {
        voiceEngine.stopAndCommit()
        return
      }
      if presentationStyle == .voiceCompact {
        startVoiceListening()
        return
      }
      if overlayQuickSelection == -2 {
        openSettings()
      } else if overlayQuickSelection == -1 {
        model.presentAssistantPromptInput()
      } else if overlayQuickSelection >= 0 && overlayQuickSelection < quickCommands.count {
        submitCommand(quickCommands[overlayQuickSelection], autoDismissOnSuccess: false)
      }
    default:
      break
    }
  }

  func handleSettingsNavigation(_ action: InputAction) {
    guard let model else { return }
    let count = 7
    switch action {
    case .back:
      closeSettings()
    case .up:
      settingsSelection = max(0, settingsSelection - 1)
    case .down:
      settingsSelection = min(count - 1, settingsSelection + 1)
    case .select:
      switch settingsSelection {
      case 0:
        var next = config
        next.provider = next.provider == .deepseekOfficial ? .openaiCompatible : .deepseekOfficial
        next.model = next.provider.defaultModel
        next.baseURL = ""
        saveConfig(next)
      case 1:
        model.presentAssistantModelInput()
      case 2:
        model.presentAssistantAPIKeyInput()
      case 3:
        model.presentAssistantBaseURLInput()
      case 4:
        Task {
          let mic = await SystemPermissions.requestMicrophoneForSetup()
          let speech = await SystemPermissions.requestSpeechRecognitionForSetup()
          await MainActor.run {
            self.objectWillChange.send()
            if mic == .denied { SystemPermissions.openPrivacyPane("Privacy_Microphone") }
            else if speech == .denied { SystemPermissions.openPrivacyPane("Privacy_SpeechRecognition") }
            model.showToast(mic == .granted && speech == .granted ? L("语音识别与麦克风已授权") : L("请在系统设置中允许麦克风与语音识别"))
          }
        }
      case 5:
        resetSession()
        model.showToast(L("已重置助手对话"))
      case 6:
        Task { await restartRuntime() }
        model.showToast(L("正在重启 DeepSeek Harness…"))
      default:
        break
      }
    default:
      break
    }
  }

  // MARK: - Runtime Lifecycle

  func ensureRuntimeStarted(silent: Bool) async {
    guard let model else { return }
    if isInitialized, let proc = process, proc.isRunning { return }
    guard runtimeState != "starting" else { return }

    guard let nodePath = Self.resolveNodeExecutable(),
          let dshPath = Self.resolveDSHBinPath() else {
      runtimeState = "missing-runtime"
      if !silent {
        statusMessage = L("未检测到 DeepSeek Harness 运行时（请安装 Node 24 与 @deepseek-ai/dsh）")
      }
      return
    }

    runtimeState = "starting"
    statusMessage = L("正在启动 DeepSeek Harness…")

    do {
      try FileManager.default.createDirectory(at: Self.dshHomeDirectory, withIntermediateDirectories: true)

      if let srcPlugin = Self.resolveSourcePluginPath() {
        let srcURL = URL(fileURLWithPath: srcPlugin)
        if FileManager.default.fileExists(atPath: Self.runtimePluginURL.path) {
          try FileManager.default.removeItem(at: Self.runtimePluginURL)
        }
        try FileManager.default.copyItem(at: srcURL, to: Self.runtimePluginURL)
      }
      guard FileManager.default.fileExists(atPath: Self.runtimePluginURL.path) else {
        throw MTVError.message(L("未找到 MacTV 控制插件文件"))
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
    cancelAutoDismiss()
    voiceEngine.cancel()
    restoreDuckedVolumeIfNeeded()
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

  func submitCommand(_ rawText: String, autoDismissOnSuccess: Bool = false) {
    let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return }
    draftText = ""
    voiceNotice = nil
    cancelAutoDismiss()
    Task { [weak self] in
      guard let self else { return }
      let res = await self.runPrompt(text)
      if autoDismissOnSuccess && res.ok && !res.tools.isEmpty && self.presentationStyle == .voiceCompact {
        self.scheduleAutoDismiss(afterSeconds: 4.5)
      }
    }
  }

  /// Sends a natural-language instruction through DeepSeek Harness and returns the final assistant reply.
  @discardableResult
  func runPrompt(_ text: String) async -> (ok: Bool, reply: String, tools: [String]) {
    userMutatedVolumeInTurn = false
    guard hasAPIKey else {
      let msg = L("请先在「设置 → 通用设置 → AI 控制助手」配置 API Key")
      turns.append(DeepSeekAssistantTurn(userText: text, replyText: "", isFinished: true, errorText: msg))
      statusMessage = msg
      return (false, msg, [])
    }

    await ensureRuntimeStarted(silent: false)
    guard isInitialized else {
      let msg = statusMessage.isEmpty ? L("DeepSeek Harness 未就绪") : statusMessage
      turns.append(DeepSeekAssistantTurn(userText: text, replyText: "", isFinished: true, errorText: msg))
      return (false, msg, [])
    }

    let turn = DeepSeekAssistantTurn(userText: text)
    turns.append(turn)
    if turns.count > 12 { turns.removeFirst(turns.count - 12) }
    let turnID = turn.id
    runtimeState = "running"
    statusMessage = L("正在思考…")

    do {
      let promptID = allocateRPCID()
      let promptData = try DeepSeekJSONRPCProtocol.encodeSessionPrompt(id: promptID, sessionId: sessionID, text: text)
      _ = try await sendRPC(id: promptID, payload: promptData, timeoutSeconds: 20)

      let waitID = allocateRPCID()
      let waitData = try DeepSeekJSONRPCProtocol.encodeSessionWait(id: waitID, sessionId: sessionID)
      _ = try await sendRPC(id: waitID, payload: waitData, timeoutSeconds: 75)

      if let idx = turns.firstIndex(where: { $0.id == turnID }) {
        turns[idx].isFinished = true
        let finalReply = turns[idx].replyText.trimmingCharacters(in: .whitespacesAndNewlines)
        let usedTools = turns[idx].tools.map(\.name)
        if finalReply.isEmpty && turns[idx].errorText == nil {
          turns[idx].replyText = usedTools.isEmpty ? L("已完成") : L("已执行完成")
        }
        runtimeState = "ready"
        statusMessage = L("DeepSeek Harness 已就绪")
        return (true, turns[idx].replyText, usedTools)
      }
      runtimeState = "ready"
      return (true, "", [])
    } catch {
      let errMsg = error.localizedDescription
      if let idx = turns.firstIndex(where: { $0.id == turnID }) {
        turns[idx].errorText = errMsg
        turns[idx].isFinished = true
      }
      runtimeState = isInitialized ? "ready" : "error"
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
    case let .toolCall(sid, callId, name, arguments):
      guard sid == sessionID, !turns.isEmpty else { return }
      let idx = turns.count - 1
      let label = DeepSeekJSONRPCProtocol.displayLabel(forToolName: name, argumentsJSON: arguments)
      let trace = DeepSeekToolCallTrace(
        id: callId.isEmpty ? UUID().uuidString : callId,
        name: name,
        label: label,
        completed: false,
        isError: false
      )
      turns[idx].tools.append(trace)
      statusMessage = L("正在\(label)…")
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
