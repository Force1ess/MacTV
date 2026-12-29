import AVFoundation
import Foundation
import MTVCore
import Speech

/// Native macOS on-device Speech Recognition + live microphone engine for MacTV.
/// Uses `VoiceEndpointDetector` combining:
/// 1. Virtual remote mic stream-end detection (MiRemoteV 2ch digital-zero drop on remote button release)
/// 2. Live acoustic RMS VAD + transcript stability (NEVER cuts off mid-sentence while user is speaking!)
/// 3. Graceful `endAudio()` trailing-word flush window so the last words of a sentence are never clipped.
@MainActor final class VoiceSpeechEngine: ObservableObject {
  enum Mode: String, Equatable {
    case assistant
    case dictation
  }

  @Published private(set) var isListening = false
  @Published private(set) var audioLevel: Float = 0
  @Published private(set) var partialTranscript = ""
  @Published private(set) var lastError: String?
  @Published private(set) var activeMode: Mode?

  private var audioEngine: AVAudioEngine?
  private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
  private var recognitionTask: SFSpeechRecognitionTask?
  private var pollTimer: Task<Void, Never>?
  private var flushTimer: Task<Void, Never>?
  private var detector = VoiceEndpointDetector(startedAt: 0)
  private var isEndingAudio = false
  private var latestTranscript = ""
  private var didDeliverFinal = false
  private var onFinalCallback: ((String) -> Void)?
  private var onErrorCallback: ((String) -> Void)?
  private var onPartialCallback: ((String) -> Void)?

  static let tvContextualStrings: [String] = [
    "哔哩哔哩", "B站", "夸克网盘", "YouTube", "网易云音乐", "电视直播",
    "Moonlight", "RetroArch", "王国之泪", "塞尔达",
    "CCTV-1", "CCTV-5", "CCTV-5+", "CCTV-6", "CCTV-13", "湖南卫视", "浙江卫视", "东方卫视",
    "下一集", "上一集", "清晰度", "1080P", "4K", "原画", "倍速",
    "响度均衡", "静音", "取消静音", "调大音量", "调小音量", "影片库", "推荐", "热门", "排行榜",
  ]

  // MARK: - Live Microphone Recognition

  func startLiveCapture(
    mode: Mode,
    onPartial: @escaping (String) -> Void,
    onFinal: @escaping (String) -> Void,
    onError: @escaping (String) -> Void
  ) {
    cancel()
    lastError = nil
    partialTranscript = ""
    latestTranscript = ""
    isEndingAudio = false
    didDeliverFinal = false
    activeMode = mode
    onPartialCallback = onPartial
    onFinalCallback = onFinal
    onErrorCallback = onError

    Task { @MainActor [weak self] in
      guard let self else { return }
      let permError = await self.ensurePermissionsForLiveCapture()
      if let permError {
        self.fail(permError)
        return
      }
      self.beginAudioEngineSession(mode: mode)
    }
  }

  private func ensurePermissionsForLiveCapture() async -> String? {
    let micState = SystemPermissions.microphoneStatus()
    if micState == .denied {
      return L("麦克风权限未开启，请在系统设置中允许 MacTV 使用麦克风")
    }
    if micState == .notRequested {
      let granted = await SystemPermissions.requestMicrophoneForSetup()
      if granted != .granted {
        return L("需要麦克风权限才能使用语音控制")
      }
    }

    let speechState = SystemPermissions.speechRecognitionStatus()
    if speechState == .denied {
      return L("语音识别权限未开启，请在系统设置中允许 MacTV 使用语音识别")
    }
    if speechState == .notRequested {
      let granted = await SystemPermissions.requestSpeechRecognitionForSetup()
      if granted != .granted {
        return L("需要语音识别权限才能听懂语音指令")
      }
    }
    return nil
  }

  private func beginAudioEngineSession(mode: Mode) {
    guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN")) ?? SFSpeechRecognizer(),
          recognizer.isAvailable else {
      fail(L("语音识别服务当前不可用"))
      return
    }

    let request = SFSpeechAudioBufferRecognitionRequest()
    request.shouldReportPartialResults = true
    request.contextualStrings = Self.tvContextualStrings
    if recognizer.supportsOnDeviceRecognition {
      request.requiresOnDeviceRecognition = true
    }
    request.taskHint = mode == .dictation ? .search : .dictation
    self.recognitionRequest = request

    let engine = AVAudioEngine()
    let inputNode = engine.inputNode
    let format = inputNode.outputFormat(forBus: 0)
    guard format.channelCount > 0, format.sampleRate > 0 else {
      fail(L("未检测到可用的麦克风输入设备"))
      return
    }

    let startNow = ProcessInfo.processInfo.systemUptime
    self.detector = VoiceEndpointDetector(startedAt: startNow)
    self.isEndingAudio = false

    inputNode.removeTap(onBus: 0)
    inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self, weak request] buffer, _ in
      request?.append(buffer)
      let stats = Self.computeAudioStats(buffer)
      let now = ProcessInfo.processInfo.systemUptime
      Task { @MainActor [weak self] in
        guard let self, self.isListening, !self.isEndingAudio else { return }
        self.detector.recordAudioFrame(rms: stats.rms, peak: stats.peak, at: now)
        self.audioLevel = self.audioLevel * 0.55 + stats.normalizedLevel * 0.45
      }
    }

    engine.prepare()
    do {
      try engine.start()
    } catch {
      inputNode.removeTap(onBus: 0)
      fail(L("无法启动麦克风录音：\(error.localizedDescription)"))
      return
    }

    self.audioEngine = engine
    self.isListening = true
    self.audioLevel = 0.08

    // Periodic endpoint evaluation (every 120ms) — respects live mic energy & remote stream drain
    pollTimer = Task { @MainActor [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: .milliseconds(120))
        guard let self, self.isListening, !self.isEndingAudio, !self.didDeliverFinal else { break }
        let now = ProcessInfo.processInfo.systemUptime
        switch self.detector.evaluate(at: now) {
        case .keepListening:
          break
        case .commit:
          self.beginGracefulFlushAndCommit()
        case .timeoutNoSpeech:
          self.fail(L("没听到声音，再按一次麦克风试试"))
        }
      }
    }

    self.recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
      Task { @MainActor [weak self] in
        guard let self, !self.didDeliverFinal else { return }
        if let result {
          let text = result.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)
          if !text.isEmpty {
            let changed = text != self.latestTranscript
            self.latestTranscript = text
            self.partialTranscript = text
            if changed {
              self.detector.recordTranscriptChange(at: ProcessInfo.processInfo.systemUptime)
              self.onPartialCallback?(text)
            }
          }
          // Only finalize immediately on `isFinal` when we are already flushing/ending audio,
          // OR when no live audio has arrived recently. Never cut off mid-sentence while user is speaking!
          if result.isFinal {
            let now = ProcessInfo.processInfo.systemUptime
            let recentlySpeaking = self.detector.hasSeenSpeechEnergy && (now - self.detector.lastSpeechActivityAt) < 1.2
            if self.isEndingAudio || !recentlySpeaking {
              self.completeWithCurrentTranscript()
            }
          }
        } else if let error {
          if !self.latestTranscript.isEmpty {
            self.completeWithCurrentTranscript()
          } else {
            let ns = error as NSError
            if ns.code == 1110 || ns.code == 216 {
              self.fail(L("没听清，再说一次试试"))
            } else {
              self.fail(L("语音识别出错：\(error.localizedDescription)"))
            }
          }
        }
      }
    }
  }

  /// Stops recording gracefully, flushing trailing audio through the recognizer before committing.
  func stopAndCommit() {
    guard isListening, !didDeliverFinal else { return }
    beginGracefulFlushAndCommit()
  }

  /// Cancels active listening immediately with zero callbacks fired.
  func cancel() {
    pollTimer?.cancel(); pollTimer = nil
    flushTimer?.cancel(); flushTimer = nil
    teardownAudioEngineOnly()
    recognitionTask?.cancel()
    recognitionTask = nil
    didDeliverFinal = true
    isEndingAudio = false
    isListening = false
    audioLevel = 0
    partialTranscript = ""
    latestTranscript = ""
    activeMode = nil
    onPartialCallback = nil
    onFinalCallback = nil
    onErrorCallback = nil
  }

  // MARK: - Real Audio File Recognition (for TTS / Automated Voice Testing)

  func transcribeAudioFile(
    url: URL,
    mode: Mode,
    onPartial: ((String) -> Void)? = nil
  ) async -> (ok: Bool, transcript: String, error: String?) {
    cancel()
    guard FileManager.default.fileExists(atPath: url.path) else {
      return (false, "", "音频文件不存在：\(url.path)")
    }
    let speechState = SystemPermissions.speechRecognitionStatus()
    if speechState == .denied {
      return (false, "", "语音识别权限未开启")
    }
    if speechState == .notRequested {
      let granted = await SystemPermissions.requestSpeechRecognitionForSetup()
      if granted != .granted {
        return (false, "", "语音识别未获授权")
      }
    }
    guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN")) ?? SFSpeechRecognizer(),
          recognizer.isAvailable else {
      return (false, "", "语音识别服务不可用")
    }

    isListening = true
    activeMode = mode
    audioLevel = 0.45
    partialTranscript = ""
    lastError = nil

    let request = SFSpeechURLRecognitionRequest(url: url)
    request.shouldReportPartialResults = true
    request.contextualStrings = Self.tvContextualStrings
    if recognizer.supportsOnDeviceRecognition {
      request.requiresOnDeviceRecognition = true
    }
    request.taskHint = mode == .dictation ? .search : .dictation

    return await withCheckedContinuation { continuation in
      var resumed = false
      var bestText = ""

      let finish: (Bool, String, String?) -> Void = { [weak self] ok, text, err in
        guard !resumed else { return }
        resumed = true
        self?.recognitionTask?.cancel()
        self?.recognitionTask = nil
        self?.isListening = false
        self?.audioLevel = 0
        self?.activeMode = nil
        if let err { self?.lastError = err }
        continuation.resume(returning: (ok, text, err))
      }

      let timeoutTask = Task { @MainActor in
        try? await Task.sleep(for: .seconds(12))
        if !resumed {
          if !bestText.isEmpty {
            finish(true, bestText, nil)
          } else {
            finish(false, "", "音频语音识别超时")
          }
        }
      }

      self.recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
        Task { @MainActor in
          if let result {
            let text = result.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
              bestText = text
              self?.partialTranscript = text
              onPartial?(text)
            }
            if result.isFinal {
              timeoutTask.cancel()
              finish(!bestText.isEmpty, bestText, bestText.isEmpty ? "未识别出有效语音" : nil)
            }
          } else if let error {
            timeoutTask.cancel()
            if !bestText.isEmpty {
              finish(true, bestText, nil)
            } else {
              finish(false, "", error.localizedDescription)
            }
          }
        }
      }
    }
  }

  // MARK: - Internal Helpers

  /// Ends microphone input and gives `SFSpeechRecognizer` up to 750ms to flush the last decoded words
  /// (`result.isFinal`) before delivering the final transcript.
  private func beginGracefulFlushAndCommit() {
    guard !isEndingAudio, !didDeliverFinal else { return }
    isEndingAudio = true
    pollTimer?.cancel(); pollTimer = nil
    teardownAudioEngineOnly() // Calls recognitionRequest?.endAudio() so ASR flushes buffered speech
    audioLevel = 0.05

    flushTimer?.cancel()
    flushTimer = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .milliseconds(750))
      guard let self, !self.didDeliverFinal else { return }
      if !self.latestTranscript.isEmpty {
        self.completeWithCurrentTranscript()
      } else {
        self.fail(L("没听清，再说一次试试"))
      }
    }
  }

  private func teardownAudioEngineOnly() {
    if let engine = audioEngine {
      engine.inputNode.removeTap(onBus: 0)
      engine.stop()
    }
    audioEngine = nil
    recognitionRequest?.endAudio()
    recognitionRequest = nil
  }

  private func completeWithCurrentTranscript() {
    guard !didDeliverFinal else { return }
    didDeliverFinal = true
    pollTimer?.cancel(); pollTimer = nil
    flushTimer?.cancel(); flushTimer = nil
    teardownAudioEngineOnly()
    recognitionTask?.finish()
    recognitionTask = nil

    let text = latestTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
    let cb = onFinalCallback
    isEndingAudio = false
    isListening = false
    audioLevel = 0
    activeMode = nil
    onPartialCallback = nil
    onFinalCallback = nil
    onErrorCallback = nil

    if !text.isEmpty {
      cb?(text)
    }
  }

  private func fail(_ message: String) {
    guard !didDeliverFinal else { return }
    didDeliverFinal = true
    pollTimer?.cancel(); pollTimer = nil
    flushTimer?.cancel(); flushTimer = nil
    teardownAudioEngineOnly()
    recognitionTask?.cancel()
    recognitionTask = nil

    let cb = onErrorCallback
    lastError = message
    isEndingAudio = false
    isListening = false
    audioLevel = 0
    activeMode = nil
    onPartialCallback = nil
    onFinalCallback = nil
    onErrorCallback = nil
    cb?(message)
  }

  private nonisolated static func computeAudioStats(_ buffer: AVAudioPCMBuffer) -> (rms: Float, peak: Float, normalizedLevel: Float) {
    guard let channelData = buffer.floatChannelData else { return (0, 0, 0.04) }
    let frameCount = Int(buffer.frameLength)
    guard frameCount > 0 else { return (0, 0, 0.04) }
    let samples = channelData[0]
    var sum: Float = 0
    var peak: Float = 0
    for i in 0..<frameCount {
      let s = samples[i]
      sum += s * s
      let a = abs(s)
      if a > peak { peak = a }
    }
    let rms = sqrt(sum / Float(frameCount))
    let db = 20 * log10(max(rms, 1e-6))
    let normalized = min(max((db + 52) / 48, 0.04), 1.0)
    return (rms, peak, normalized)
  }
}
