import AVFoundation
import Foundation
import MTVCore
import Speech

/// Native macOS on-device Speech Recognition + live microphone engine for MacTV.
/// - Powers the living-room AI Voice Assistant (with real-time transcript, smooth audio level metering,
///   and natural silence endpointing).
/// - Also supports deterministic real-audio-file recognition (`SFSpeechURLRecognitionRequest`) so both
///   voice dictation and voice assistant pipelines can be thoroughly tested using real TTS audio files.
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
  private var silenceTimer: Task<Void, Never>?
  private var initialTimeoutTimer: Task<Void, Never>?
  private var hasReceivedSpeech = false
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
    hasReceivedSpeech = false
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

    inputNode.removeTap(onBus: 0)
    inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self, weak request] buffer, _ in
      request?.append(buffer)
      let rms = Self.computeNormalizedRMS(buffer)
      Task { @MainActor [weak self] in
        guard let self, self.isListening else { return }
        // Smooth attack/release for fluid Apple-TV waveform motion
        self.audioLevel = self.audioLevel * 0.55 + rms * 0.45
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

    // Guard against staying stuck in listening state if nobody speaks
    initialTimeoutTimer = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .seconds(6.5))
      guard let self, self.isListening, !self.hasReceivedSpeech else { return }
      self.fail(L("没听到声音，再按一次麦克风试试"))
    }

    self.recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
      Task { @MainActor [weak self] in
        guard let self, !self.didDeliverFinal else { return }
        if let result {
          let text = result.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)
          if !text.isEmpty {
            self.hasReceivedSpeech = true
            self.initialTimeoutTimer?.cancel()
            self.initialTimeoutTimer = nil
            self.latestTranscript = text
            self.partialTranscript = text
            self.onPartialCallback?(text)
            self.resetSilenceEndpointTimer()
          }
          if result.isFinal {
            self.completeWithCurrentTranscript()
          }
        } else if let error {
          if self.hasReceivedSpeech && !self.latestTranscript.isEmpty {
            self.completeWithCurrentTranscript()
          } else {
            let ns = error as NSError
            // Code 216 / 1110 = cancelled or no speech detected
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

  /// Stops recording and immediately delivers whatever speech has been recognized so far.
  func stopAndCommit() {
    guard isListening else { return }
    teardownAudioEngineOnly()
    if !latestTranscript.isEmpty {
      completeWithCurrentTranscript()
    } else {
      // Give recognizer a brief 350ms grace period to flush trailing buffer before cancelling
      silenceTimer?.cancel()
      silenceTimer = Task { @MainActor [weak self] in
        try? await Task.sleep(for: .milliseconds(350))
        guard let self, !self.didDeliverFinal else { return }
        if !self.latestTranscript.isEmpty {
          self.completeWithCurrentTranscript()
        } else {
          self.cancel()
        }
      }
    }
  }

  /// Cancels active listening immediately with zero callbacks fired.
  func cancel() {
    silenceTimer?.cancel(); silenceTimer = nil
    initialTimeoutTimer?.cancel(); initialTimeoutTimer = nil
    teardownAudioEngineOnly()
    recognitionTask?.cancel()
    recognitionTask = nil
    didDeliverFinal = true
    isListening = false
    audioLevel = 0
    partialTranscript = ""
    latestTranscript = ""
    hasReceivedSpeech = false
    activeMode = nil
    onPartialCallback = nil
    onFinalCallback = nil
    onErrorCallback = nil
  }

  // MARK: - Real Audio File Recognition (for TTS / Automated Voice Testing)

  /// Recognizes a real local audio file (`.aiff`, `.wav`, `.m4a`, etc. generated via macOS `say` TTS)
  /// through Apple's real `SFSpeechRecognizer` engine and emits partial/final callbacks.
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

  private func resetSilenceEndpointTimer() {
    silenceTimer?.cancel()
    silenceTimer = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .milliseconds(1350))
      guard let self, self.isListening, !self.didDeliverFinal else { return }
      self.completeWithCurrentTranscript()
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
    silenceTimer?.cancel(); silenceTimer = nil
    initialTimeoutTimer?.cancel(); initialTimeoutTimer = nil
    teardownAudioEngineOnly()
    recognitionTask?.finish()
    recognitionTask = nil

    let text = latestTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
    let cb = onFinalCallback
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
    silenceTimer?.cancel(); silenceTimer = nil
    initialTimeoutTimer?.cancel(); initialTimeoutTimer = nil
    teardownAudioEngineOnly()
    recognitionTask?.cancel()
    recognitionTask = nil

    let cb = onErrorCallback
    lastError = message
    isListening = false
    audioLevel = 0
    activeMode = nil
    onPartialCallback = nil
    onFinalCallback = nil
    onErrorCallback = nil
    cb?(message)
  }

  private nonisolated static func computeNormalizedRMS(_ buffer: AVAudioPCMBuffer) -> Float {
    guard let channelData = buffer.floatChannelData else { return 0 }
    let frameCount = Int(buffer.frameLength)
    guard frameCount > 0 else { return 0 }
    let samples = channelData[0]
    var sum: Float = 0
    for i in 0..<frameCount {
      let s = samples[i]
      sum += s * s
    }
    let rms = sqrt(sum / Float(frameCount))
    // Convert dB (-55..0) to 0.0..1.0 range for crisp living-room waveform animation
    let db = 20 * log10(max(rms, 1e-6))
    let normalized = (db + 52) / 48
    return min(max(normalized, 0.04), 1.0)
  }
}
