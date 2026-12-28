import MTVCore
import SwiftUI

struct DeepSeekAssistantOverlay: View {
  @ObservedObject var model: AppModel
  @ObservedObject var harness: DeepSeekHarnessController

  private var statusColor: Color {
    switch harness.runtimeState {
    case "running": return .cyan
    case "ready": return harness.hasAPIKey ? .green : .orange
    case "starting": return .yellow
    default: return .secondary
    }
  }

  private var statusLabel: String {
    switch harness.runtimeState {
    case "running": return L("执行中")
    case "starting": return L("启动中")
    case "ready": return harness.hasAPIKey ? L("已就绪") : L("待配置 Key")
    case "missing-runtime": return L("未安装运行时")
    case "error": return L("连接异常")
    default: return L("待机")
    }
  }

  var body: some View {
    ZStack(alignment: .bottom) {
      Color.black.opacity(0.45)
        .ignoresSafeArea()
        .onTapGesture { harness.closeOverlay() }

      VStack(alignment: .leading, spacing: 18) {
        // Header
        HStack(spacing: 12) {
          HStack(spacing: 10) {
            Image(systemName: "sparkles")
              .font(.system(size: 20, weight: .semibold))
              .foregroundStyle(Color.cyan)
            Text("DeepSeek Harness")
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

        // Latest conversation turn / tool execution trace
        if let latest = harness.turns.last {
          VStack(alignment: .leading, spacing: 12) {
            Text(latest.userText)
              .font(.system(size: 17, weight: .semibold))
              .foregroundStyle(.secondary)
              .lineLimit(2)

            if !latest.tools.isEmpty {
              ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                  ForEach(latest.tools) { trace in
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
              HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text(harness.statusMessage.isEmpty ? L("正在思考…") : harness.statusMessage)
                  .font(.system(size: 16))
                  .foregroundStyle(.secondary)
              }
            }
          }
          .padding(18)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }

        // Command input bar (opens unified voice / TV keyboard / phone companion input)
        TVButton(
          selected: harness.overlayQuickSelection == -1,
          action: { model.presentAssistantPromptInput() },
          hover: { harness.overlayQuickSelection = -1 }
        ) {
          HStack(spacing: 14) {
            Image(systemName: "mic.fill")
              .font(.system(size: 18, weight: .semibold))
              .foregroundStyle(Color.cyan)
            Text(harness.hasAPIKey ? L("说出或输入控制指令…") : L("前往设置配置 API Key 后开始使用"))
              .font(.system(size: 19, weight: .medium))
              .foregroundStyle(.secondary)
            Spacer()
            Text(harness.config.effectiveModel)
              .font(.system(size: 13, weight: .semibold))
              .foregroundStyle(.tertiary)
              .padding(.horizontal, 10).padding(.vertical, 5)
              .background(.primary.opacity(0.06), in: Capsule())
          }
          .padding(.horizontal, 20)
          .frame(maxWidth: .infinity, minHeight: 62)
          .background(.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }

        // Quick command chips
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
      .padding(28)
      .frame(width: 840)
      .tvPopupSurface(radius: 28)
      .padding(.bottom, 42)
    }
  }
}

struct DeepSeekAssistantSettingsPanel: View {
  @ObservedObject var model: AppModel
  @ObservedObject var harness: DeepSeekHarnessController

  private var runtimeBadge: String {
    switch harness.runtimeState {
    case "ready": return harness.runtimeServerInfo.isEmpty ? L("运行中") : harness.runtimeServerInfo
    case "running": return L("执行任务中")
    case "starting": return L("正在启动")
    case "missing-runtime": return L("未安装运行时")
    case "error": return L("启动失败")
    default: return L("待机")
    }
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
          row(4, symbol: "trash", title: L("重置对话"), value: "\(harness.turns.count)") {
            harness.resetSession()
            model.showToast(L("已重置助手对话"))
          }
          row(5, symbol: "arrow.clockwise", title: L("重启引擎"), value: harness.bridgePort > 0 ? "15 工具" : "") {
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
      .frame(maxWidth: .infinity, minHeight: 62, maxHeight: 62)
      .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
  }
}
