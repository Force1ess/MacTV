import MTVCore
import SwiftUI

/// Fluid Apple TV Siri-style audio level waveform for live voice listening.
private struct VoiceWaveformView: View {
  let level: Float
  let isActive: Bool
  private let weights: [CGFloat] = [0.42, 0.72, 0.96, 1.0, 0.88, 0.66, 0.40]

  var body: some View {
    HStack(spacing: 4) {
      ForEach(Array(weights.enumerated()), id: \.offset) { idx, weight in
        let amp = isActive ? max(0.18, CGFloat(level) * weight) : 0.16
        let height = 8 + amp * 22
        Capsule(style: .continuous)
          .fill(
            LinearGradient(
              colors: [Color.cyan, Color.blue.opacity(0.95), Color.indigo],
              startPoint: .top,
              endPoint: .bottom
            )
          )
          .frame(width: 4, height: height)
          .animation(.spring(response: 0.16, dampingFraction: 0.72), value: level)
      }
    }
    .frame(height: 32)
  }
}

struct DeepSeekAssistantOverlay: View {
  @ObservedObject var model: AppModel
  @ObservedObject var harness: DeepSeekHarnessController

  private var isCompactVoice: Bool {
    harness.presentationStyle == .voiceCompact
  }

  private var isListening: Bool {
    harness.voiceEngine.isListening
  }

  private var isRunning: Bool {
    harness.runtimeState == "running"
  }

  private var statusColor: Color {
    if isListening { return .cyan }
    switch harness.runtimeState {
    case "running": return .cyan
    case "ready": return harness.hasAPIKey ? .green : .orange
    case "starting": return .yellow
    default: return .secondary
    }
  }

  private var statusLabel: String {
    if isListening { return L("聆听中") }
    switch harness.runtimeState {
    case "running": return L("执行中")
    case "starting": return L("启动中")
    case "ready": return harness.hasAPIKey ? L("已就绪") : L("待配置 Key")
    case "missing-runtime": return L("未安装运行时")
    case "error": return L("连接异常")
    default: return L("待机")
    }
  }

  private var accentGradient: LinearGradient {
    LinearGradient(
      colors: isListening
        ? [Color.cyan, Color.blue, Color.purple]
        : (isRunning ? [Color.cyan.opacity(0.9), Color.indigo.opacity(0.9)] : [Color.white.opacity(0.18), Color.white.opacity(0.06)]),
      startPoint: .leading,
      endPoint: .trailing
    )
  }

  var body: some View {
    ZStack(alignment: .bottom) {
      if isCompactVoice {
        // Subtle bottom scrim so video playback stays unobstructed and crisp
        LinearGradient(
          colors: [.clear, .black.opacity(0.32), .black.opacity(0.68)],
          startPoint: .top,
          endPoint: .bottom
        )
        .frame(height: 340)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .ignoresSafeArea()
        .allowsHitTesting(false)

        compactVoiceDock
          .padding(.bottom, 44)
          .transition(.move(edge: .bottom).combined(with: .opacity))
      } else {
        Color.black.opacity(0.42)
          .ignoresSafeArea()
          .onTapGesture { harness.closeOverlay() }

        interactiveDrawer
          .padding(.bottom, 42)
          .transition(.move(edge: .bottom).combined(with: .opacity))
      }
    }
    .animation(.spring(response: 0.30, dampingFraction: 0.86), value: isCompactVoice)
    .animation(.spring(response: 0.24, dampingFraction: 0.85), value: isListening)
  }

  // MARK: - Compact Siri-Style Living-Room Voice Pill

  private var compactVoiceDock: some View {
    VStack(alignment: .leading, spacing: 14) {
      if isListening {
        HStack(spacing: 16) {
          ZStack {
            Circle()
              .fill(Color.cyan.opacity(0.18))
              .frame(width: 46, height: 46)
            Image(systemName: "mic.fill")
              .font(.system(size: 20, weight: .semibold))
              .foregroundStyle(Color.cyan)
          }

          VStack(alignment: .leading, spacing: 4) {
            Text(harness.voiceEngine.partialTranscript.isEmpty ? L("请说话…") : harness.voiceEngine.partialTranscript)
              .font(.system(size: 22, weight: .semibold))
              .foregroundStyle(harness.voiceEngine.partialTranscript.isEmpty ? .secondary : .primary)
              .lineLimit(2)
          }

          Spacer(minLength: 12)

          VoiceWaveformView(level: harness.voiceEngine.audioLevel, isActive: true)
        }
      } else if let notice = harness.voiceNotice, !notice.isEmpty {
        HStack(spacing: 14) {
          Image(systemName: "waveform.slash")
            .font(.system(size: 20, weight: .semibold))
            .foregroundStyle(.orange)
          Text(notice)
            .font(.system(size: 19, weight: .medium))
            .lineLimit(2)
          Spacer()
        }
      } else if let latest = harness.turns.last {
        VStack(alignment: .leading, spacing: 10) {
          HStack(spacing: 10) {
            Image(systemName: "sparkles")
              .font(.system(size: 17, weight: .semibold))
              .foregroundStyle(Color.cyan)
            Text(latest.userText)
              .font(.system(size: 16, weight: .semibold))
              .foregroundStyle(.secondary)
              .lineLimit(1)
            Spacer()
            if !latest.isFinished {
              ProgressView().controlSize(.small)
            }
          }

          if !latest.tools.isEmpty {
            toolTraceRow(latest.tools)
          }

          if let err = latest.errorText, !err.isEmpty {
            Text(err)
              .font(.system(size: 17, weight: .medium))
              .foregroundStyle(.orange)
              .lineLimit(3)
          } else if !latest.replyText.isEmpty {
            Text(latest.replyText)
              .font(.system(size: 20, weight: .medium))
              .lineLimit(3)
              .fixedSize(horizontal: false, vertical: true)
          } else if !latest.isFinished {
            Text(harness.statusMessage.isEmpty ? L("正在处理…") : harness.statusMessage)
              .font(.system(size: 17, weight: .medium))
              .foregroundStyle(.secondary)
          }
        }
      }
    }
    .padding(.horizontal, 26)
    .padding(.vertical, 20)
    .frame(width: 720)
    .tvPopupSurface(radius: 26)
    .overlay(
      RoundedRectangle(cornerRadius: 26, style: .continuous)
        .strokeBorder(accentGradient, lineWidth: (isListening || isRunning) ? 1.8 : 1.0)
    )
    .shadow(color: isListening ? Color.cyan.opacity(0.28) : Color.black.opacity(0.35), radius: 28, y: 12)
  }

  // MARK: - Interactive Command Drawer

  private var interactiveDrawer: some View {
    VStack(alignment: .leading, spacing: 18) {
      // Header
      HStack(spacing: 12) {
        HStack(spacing: 10) {
          Image(systemName: "sparkles")
            .font(.system(size: 20, weight: .semibold))
            .foregroundStyle(Color.cyan)
          Text(L("AI 控制助手"))
            .font(.system(size: 22, weight: .bold))
        }
        HStack(spacing: 6) {
          Circle().fill(statusColor).frame(width: 8, height: 8)
          Text(statusLabel).font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(.primary.opacity(0.08), in: Capsule())

        Spacer()

        TVButton(
          selected: harness.overlayQuickSelection == -2,
          action: { harness.openSettings() },
          hover: { harness.overlayQuickSelection = -2 }
        ) {
          HStack(spacing: 6) {
            Image(systemName: "slider.horizontal.3").font(.system(size: 14, weight: .semibold))
            Text(L("设置")).font(.system(size: 15, weight: .semibold))
          }
          .padding(.horizontal, 14).padding(.vertical, 8)
          .background(.primary.opacity(0.08), in: Capsule())
        }
      }

      // Live listening strip when voice is active inside drawer
      if isListening {
        HStack(spacing: 14) {
          Image(systemName: "mic.fill")
            .font(.system(size: 18, weight: .semibold))
            .foregroundStyle(Color.cyan)
          Text(harness.voiceEngine.partialTranscript.isEmpty ? L("请说话…") : harness.voiceEngine.partialTranscript)
            .font(.system(size: 19, weight: .semibold))
            .foregroundStyle(harness.voiceEngine.partialTranscript.isEmpty ? .secondary : .primary)
            .lineLimit(2)
          Spacer()
          VoiceWaveformView(level: harness.voiceEngine.audioLevel, isActive: true)
        }
        .padding(.horizontal, 18).padding(.vertical, 14)
        .background(Color.cyan.opacity(0.10), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
      } else if let notice = harness.voiceNotice, !notice.isEmpty {
        Text(notice)
          .font(.system(size: 16, weight: .medium))
          .foregroundStyle(.orange)
          .lineLimit(2)
      }

      // Latest conversation turn
      if let latest = harness.turns.last {
        VStack(alignment: .leading, spacing: 10) {
          Text(latest.userText)
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(.secondary)
            .lineLimit(2)

          if !latest.tools.isEmpty {
            toolTraceRow(latest.tools)
          }

          if let err = latest.errorText, !err.isEmpty {
            Text(err)
              .font(.system(size: 16, weight: .medium))
              .foregroundStyle(.orange)
              .lineLimit(3)
          } else if !latest.replyText.isEmpty {
            Text(latest.replyText)
              .font(.system(size: 19, weight: .medium))
              .lineLimit(4)
              .fixedSize(horizontal: false, vertical: true)
          } else if !latest.isFinished {
            HStack(spacing: 8) {
              ProgressView().controlSize(.small)
              Text(harness.statusMessage.isEmpty ? L("正在处理…") : harness.statusMessage)
                .font(.system(size: 16))
                .foregroundStyle(.secondary)
            }
          }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
      }

      // Command input bar
      TVButton(
        selected: harness.overlayQuickSelection == -1,
        action: { model.presentAssistantPromptInput() },
        hover: { harness.overlayQuickSelection = -1 }
      ) {
        HStack(spacing: 14) {
          Image(systemName: isListening ? "waveform" : "mic.fill")
            .font(.system(size: 19, weight: .semibold))
            .foregroundStyle(Color.cyan)
          Text(harness.draftText.isEmpty ? L("说出或输入想看的内容与控制指令") : harness.draftText)
            .font(.system(size: 19, weight: .medium))
            .foregroundStyle(harness.draftText.isEmpty ? .secondary : .primary)
            .lineLimit(1)
          Spacer()
          Text(L("输入"))
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(.primary.opacity(0.08), in: Capsule())
        }
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity, minHeight: 60)
        .background(.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
      }

      // Quick suggestion chips
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 10) {
          ForEach(Array(harness.quickCommands.enumerated()), id: \.offset) { idx, cmd in
            TVButton(
              selected: harness.overlayQuickSelection == idx,
              action: { harness.submitCommand(cmd) },
              hover: { harness.overlayQuickSelection = idx }
            ) {
              Text(LT(cmd))
                .font(.system(size: 16, weight: .semibold))
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(.primary.opacity(0.08), in: Capsule())
            }
          }
        }
        .padding(.vertical, 2)
      }
    }
    .padding(26)
    .frame(width: 820)
    .tvPopupSurface(radius: 28)
    .overlay(
      RoundedRectangle(cornerRadius: 28, style: .continuous)
        .strokeBorder(accentGradient, lineWidth: (isListening || isRunning) ? 1.5 : 1.0)
    )
  }

  private func toolTraceRow(_ tools: [DeepSeekToolCallTrace]) -> some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: 8) {
        ForEach(tools) { trace in
          HStack(spacing: 6) {
            if trace.completed {
              Image(systemName: trace.isError ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                .font(.system(size: 13))
                .foregroundStyle(trace.isError ? Color.orange : Color.green)
            } else {
              ProgressView().controlSize(.mini)
            }
            Text(trace.label)
              .font(.system(size: 13, weight: .semibold))
          }
          .padding(.horizontal, 12).padding(.vertical, 6)
          .background(.primary.opacity(0.09), in: Capsule())
        }
      }
    }
  }
}

struct DeepSeekAssistantSettingsPanel: View {
  @ObservedObject var model: AppModel
  @ObservedObject var harness: DeepSeekHarnessController

  private var runtimeBadge: String {
    switch harness.runtimeState {
    case "ready": return harness.runtimeServerInfo.isEmpty ? L("运行中") : L("已就绪")
    case "running": return L("执行中")
    case "starting": return L("正在启动")
    case "missing-runtime": return L("未安装运行时")
    case "error": return L("启动失败")
    default: return L("待机")
    }
  }

  private var voicePermissionSummary: String {
    let mic = SystemPermissions.microphoneStatus() == .granted
    let speech = SystemPermissions.speechRecognitionStatus() == .granted
    if mic && speech { return L("已授权") }
    if !mic && !speech { return L("去授权") }
    return mic ? L("待开启语音识别") : L("待开启麦克风")
  }

  var body: some View {
    ZStack {
      TVPopupBackdrop()
      VStack(alignment: .leading, spacing: 20) {
        HStack(alignment: .firstTextBaseline) {
          Label(L("AI 控制助手"), systemImage: "sparkles")
            .font(.system(size: 28, weight: .bold))
          Spacer()
          Text(runtimeBadge)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(.primary.opacity(0.08), in: Capsule())
        }

        VStack(spacing: 10) {
          row(0, symbol: "network", title: L("服务模式"), value: harness.config.provider.displayName) {
            var next = harness.config
            next.provider = next.provider == .deepseekOfficial ? .openaiCompatible : .deepseekOfficial
            next.model = next.provider.defaultModel
            next.baseURL = ""
            harness.saveConfig(next)
          }
          row(1, symbol: "cpu", title: L("模型"), value: harness.config.effectiveModel) {
            model.presentAssistantModelInput()
          }
          row(2, symbol: "key.fill", title: "API Key", value: harness.hasAPIKey ? L("已配置") : L("未配置")) {
            model.presentAssistantAPIKeyInput()
          }
          row(3, symbol: "link", title: L("接口地址"), value: harness.config.baseURL.isEmpty ? L("默认") : harness.config.effectiveBaseURL) {
            model.presentAssistantBaseURLInput()
          }
          row(4, symbol: "mic.fill", title: L("语音权限"), value: voicePermissionSummary) {
            Task {
              let mic = await SystemPermissions.requestMicrophoneForSetup()
              let speech = await SystemPermissions.requestSpeechRecognitionForSetup()
              await MainActor.run {
                if mic == .denied { SystemPermissions.openPrivacyPane("Privacy_Microphone") }
                else if speech == .denied { SystemPermissions.openPrivacyPane("Privacy_SpeechRecognition") }
                harness.objectWillChange.send()
              }
            }
          }
          row(5, symbol: "trash", title: L("重置对话"), value: "\(harness.turns.count)") {
            harness.resetSession()
            model.showToast(L("已重置助手对话"))
          }
          row(6, symbol: "arrow.clockwise", title: L("重启引擎"), value: harness.bridgePort > 0 ? "6 工具" : "") {
            Task { await harness.restartRuntime() }
            model.showToast(L("正在重启 DeepSeek Harness…"))
          }
        }

        if !harness.statusMessage.isEmpty {
          Text(harness.statusMessage)
            .font(.system(size: 15))
            .foregroundStyle(.secondary)
            .lineLimit(2)
        }
      }
      .padding(32)
      .frame(width: 600)
      .tvPopupSurface(radius: 28)
    }
  }

  private func row(_ index: Int, symbol: String, title: String, value: String, action: @escaping () -> Void) -> some View {
    TVButton(
      selected: harness.settingsSelection == index,
      action: action,
      hover: { harness.settingsSelection = index }
    ) {
      HStack(spacing: 14) {
        Image(systemName: symbol).font(.system(size: 19)).frame(width: 26)
        Text(title).font(.system(size: 19, weight: .semibold))
        Spacer()
        Text(value).font(.system(size: 16)).foregroundStyle(.secondary).lineLimit(1)
        Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(.tertiary)
      }
      .padding(.horizontal, 18)
      .frame(maxWidth: .infinity, minHeight: 58, maxHeight: 58)
      .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
  }
}
