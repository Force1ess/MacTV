import MTVCore
import SwiftUI

enum TVSetting: Int, CaseIterable {
  case sources, addFolder, nas, scan, engine, audio, metadata, fullscreen, accounts, history, plugins, about, appearance, navigation, information, loudness, phoneCompanion, wifi, bluetooth, aiAssistant
  var title: String { LT(["影片来源", "添加文件夹", "连接 NAS", "更新影片库", "播放器", "声音输出", "影片识别", "全屏显示", "账号登录", "观看记录", "应用与插件", "使用引导", "外观", "顶部导航", "关于 MacTV", "响度均衡", "手机遥控与输入", "Wi-Fi 网络", "蓝牙设备", "AI 控制助手"][rawValue]) }
  var subtitle: String { LT([
    "管理影片文件夹与 NAS",
    "添加本地或外置硬盘文件夹",
    "连接家庭网络 NAS",
    "扫描新增影片与海报",
    "自动选择播放引擎",
    "选择电视、耳机或扬声器",
    "匹配片名、海报与简介",
    "切换全屏与窗口模式",
    "管理哔哩哔哩与夸克登录",
    "查看与管理观看记录",
    "管理已安装应用与插件源",
    "查看快速上手引导",
    "切换深浅主题与材质",
    "自定义顶部导航栏入口",
    "版本、数据来源与开源许可",
    "增强电影人声与动态平衡",
    "固定局域网地址输入搜索与遥控",
    "连接、切换或断开无线网络",
    "添加、连接与断开蓝牙设备",
    "DeepSeek Harness 语音与自然语言控屏"
  ][rawValue]) }
  var symbol: String { ["rectangle.stack", "folder.badge.plus", "externaldrive.connected.to.line.below", "arrow.clockwise", "play.rectangle", "speaker.wave.2", "sparkles", "arrow.up.left.and.arrow.down.right", "person.crop.circle", "clock", "square.grid.2x2", "questionmark.circle", "circle.lefthalf.filled", "rectangle.topthird.inset.filled", "info.circle", "waveform.path", "iphone.gen3.radiowaves.left.and.right", "wifi", "dot.radiowaves.left.and.right", "sparkles"][rawValue] }
  static let groupTitles = ["通用设置", "影音控制", "应用设置"]
  static let groups: [[Self]] = [
    [.wifi, .bluetooth, .phoneCompanion, .aiAssistant, .appearance, .fullscreen, .about, .information],
    [.sources, .scan, .audio, .loudness],
    [.accounts, .plugins, .navigation],
  ]
  var row: Int { Self.groups.firstIndex { $0.contains(self) }.map { $0 + 1 } ?? 1 }
  var column: Int { Self.groups[row - 1].firstIndex(of: self) ?? 0 }
  static func visibleSetting(row: Int, column: Int) -> Self? {
    guard groups.indices.contains(row - 1), groups[row - 1].indices.contains(column) else { return nil }
    return groups[row - 1][column]
  }
}

struct TVSettings: View {
  @ObservedObject var model: AppModel
  private let groups = TVSetting.groupTitles
  private let symbols = ["gearshape", "play.rectangle", "square.grid.2x2"]
  private var group: Int { model.settingsGroup }
  private var items: [TVSetting] { TVSetting.groups[group - 1] }
  var body: some View {
    HStack(alignment: .top, spacing: 40) {
      VStack(alignment: .leading, spacing: 12) {
        ForEach(1...TVSetting.groups.count, id: \.self) { index in
          TVButton(selected: model.focus.row > 0 && model.settingsSidebarFocus && group == index,
            action: { chooseGroup(index); model.settingsSidebarFocus = false }, hover: { chooseGroup(index) }) {
            HStack(spacing: 14) {
              Image(systemName: symbols[index - 1]).frame(width: 26)
              Text(LT(groups[index - 1])); Spacer()
              if index == group { Image(systemName: "chevron.right").font(.system(size: 13, weight: .bold)) }
            }.font(.system(size: 21, weight: .medium)).padding(20)
              .background(.primary.opacity(group == index ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 16))
          }
        }
        Spacer(minLength: 12)
      }.frame(width: 280)
      VStack(alignment: .leading, spacing: 14) {
        Text(LT(groups[group - 1])).font(.system(size: 26, weight: .bold)).padding(.bottom, 2)
        VStack(spacing: 2) {
          ForEach(items, id: \.rawValue) { setting in
            TVButton(selected: model.focus.row > 0 && !model.settingsSidebarFocus && model.focus.column == setting.column,
              action: { model.performSetting(setting) }, hover: {
                model.settingsSidebarFocus = false; model.focus.select(row: setting.row, column: setting.column)
              }) {
              HStack(spacing: 16) {
                Image(systemName: setting.symbol).font(.system(size: 20)).frame(width: 28)
                Text(setting.title).font(.system(size: 20, weight: .medium))
                Spacer()
                if setting == .loudness {
                  TVToggleSwitch(isOn: model.loudnessEqualization)
                } else {
                  Text(value(setting)).font(.system(size: 17)).foregroundStyle(.secondary).lineLimit(1)
                  Image(systemName: "chevron.right").font(.system(size: 14, weight: .semibold)).foregroundStyle(.tertiary)
                }
              }.padding(.horizontal, 22).frame(height: 58)
            }
            .id("setting-\(setting.row)-\(setting.column)")
            if setting != items.last { Divider().padding(.horizontal, 22) }
          }
        }.padding(8).background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 22))
        if let error = model.sourceError { Text(error).font(.system(size: 16)).foregroundStyle(.orange) }
      }.frame(maxWidth: .infinity)
    }.frame(minHeight: 420).id("row-\(group)")
  }
  private func chooseGroup(_ index: Int) {
    model.settingsGroup = index; model.settingsSidebarFocus = true; model.focus.select(row: index, column: 0)
  }
  private func value(_ setting: TVSetting) -> String {
    switch setting {
    case .sources: return model.hasLibrarySource ? URL(fileURLWithPath: model.mediaSourceDisplay).lastPathComponent : L("未添加")
    case .engine: return model.preferredEngine.title
    case .appearance: return model.appearance.title
    case .audio: return L("选择")
    case .loudness: return model.loudnessEqualization ? L("开启") : L("关闭")
    case .phoneCompanion: return model.phoneCompanion.running ? ":\(PhoneCompanionService.fixedPort)" : L("未启动")
    case .wifi: return model.wifi.summaryText
    case .bluetooth: return model.bluetooth.summaryText
    case .aiAssistant: return model.deepSeekHarness.hasAPIKey ? L("已就绪") : L("待配置")
    default: return ""
    }
  }
}

private struct TVToggleSwitch: View {
  let isOn: Bool
  var body: some View {
    ZStack(alignment: isOn ? .trailing : .leading) {
      Capsule()
        .fill(isOn ? Color.green : Color.primary.opacity(0.20))
        .frame(width: 54, height: 32)
      Circle()
        .fill(Color.white)
        .frame(width: 26, height: 26)
        .shadow(color: .black.opacity(0.22), radius: 3, y: 1)
        .padding(3)
    }
    .animation(.spring(response: 0.22, dampingFraction: 0.82), value: isOn)
  }
}

struct TVAccounts: View {
  @ObservedObject var model: AppModel
  var body: some View {
    let plugins = model.accountPlugins
    ZStack {
      TVPopupBackdrop()
      VStack(alignment: .leading, spacing: 20) {
        Text(L("账号登录"))
          .font(.system(size: 28, weight: .bold))
        VStack(spacing: 12) {
          ForEach(Array(plugins.enumerated()), id: \.element.id) { index, plugin in
            TVButton(selected: model.accountSettingsIndex == index,
              action: { model.showLogin(plugin) }, hover: { model.accountSettingsIndex = index }) {
              HStack(spacing: 16) {
                if let icon = BrandIcon.image(for: plugin) {
                  let isSquircleInset = ["mtv.netease", "mtv.youtube"].contains(plugin.id)
                  Image(nsImage: icon).resizable().scaledToFit()
                    .frame(width: isSquircleInset ? 52 : 42, height: isSquircleInset ? 52 : 42)
                    .frame(width: 44, height: 44)
                    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                }
                Text(plugin.title).font(.system(size: 20, weight: .semibold))
                Spacer()
                Text(model.login.accountTitle(for: plugin)).font(.system(size: 16)).foregroundStyle(.secondary)
                Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(.tertiary)
              }
              .padding(.horizontal, 20)
              .frame(maxWidth: .infinity, minHeight: 72, maxHeight: 72)
              .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
          }
        }
      }
      .padding(32)
      .frame(width: 580)
      .tvPopupSurface(radius: 28)
    }
  }
}
