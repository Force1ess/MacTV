import SwiftUI
import MTVCore

struct MediaSessionConsent {
  let requestID: UUID
  let pluginID: String
  let host: String
  let item: MediaItem
  let fromBeginning: Bool
}

extension AppModel {
  func hasMediaSessionApproval(pluginID: String, host: String) -> Bool {
    if revokedMediaSessionScopes.contains(pluginID + "@" + host) { return false }
    if pluginID == "mtv.quark", host == FirstPartyMediaScope.quarkHost,
      CommandLine.arguments.contains("--enable-approved-quark-media-session") { return true }
    if CommandLine.arguments.contains("--ui-smoke"), !CommandLine.arguments.contains("--live-services") { return testMediaSessionApprovals.contains(pluginID + "@" + host) }
    return MediaSessionApprovalStore().permits(pluginID: pluginID, host: host)
  }
  func handleMediaSessionConsent(_ action: InputAction) {
    guard let pending = mediaSessionConsent else { return }
    switch action {
    case .up, .left: mediaSessionConsentSelection = max(0, mediaSessionConsentSelection - 1)
    case .down, .right: mediaSessionConsentSelection = min(1, mediaSessionConsentSelection + 1)
    case .select:
      guard mediaSessionConsentSelection == 0 else { mediaSessionConsent = nil; return }
      guard pending.requestID == playbackRequestID, pending.pluginID == "mtv.quark", FirstPartyMediaScope.isQuarkPlaybackHost(pending.host) else { mediaSessionConsent = nil; return }
      if CommandLine.arguments.contains("--ui-smoke") { testMediaSessionApprovals.insert(pending.pluginID + "@" + pending.host) }
      else { MediaSessionApprovalStore().approveQuarkPlaybackService() }
      revokedMediaSessionScopes.remove(pending.pluginID + "@" + pending.host)
      mediaSessionConsent = nil
      if pending.item.kind == .photo { openNativeMedia(pending.item) }
      else { play(pending.item, fromBeginning: pending.fromBeginning) }
    case .back, .menu: mediaSessionConsent = nil
    case .home: mediaSessionConsent = nil; handle(.home)
    default: break
    }
  }
}

struct MediaSessionConsentPanel: View {
  @ObservedObject var model: AppModel
  var body: some View {
    if let pending = model.mediaSessionConsent {
      TVDialog(title: L("授权夸克播放"), subtitle: L("使用当前夸克登录态读取媒体"), symbol: "play.shield", brand: "mtv.quark") {
        VStack(alignment: .leading, spacing: 16) {
          Text(L("仅用于夸克官方媒体服务，登录信息保存在本机。"))
            .font(.system(size: 18)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          Text(pending.host).font(.system(size: 13, design: .monospaced)).foregroundStyle(.tertiary)
          HStack(spacing: 14) {
            ForEach(0..<2, id: \.self) { index in
              TVButton(selected: model.mediaSessionConsentSelection == index,
                action: { model.mediaSessionConsentSelection = index; model.handle(.select) },
                hover: { model.mediaSessionConsentSelection = index }) {
                Text(index == 0 ? L("允许并打开") : L("暂不"))
                  .font(.system(size: 20, weight: index == 0 ? .semibold : .medium))
                  .frame(maxWidth: .infinity, minHeight: 54)
                  .background(.primary.opacity(index == 0 ? 0.14 : 0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
              }
            }
          }
        }
      }
    }
  }
}
