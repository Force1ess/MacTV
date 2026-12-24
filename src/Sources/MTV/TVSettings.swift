import MTVCore
import SwiftUI

enum TVSetting: Int, CaseIterable {
  case sources, addFolder, nas, scan, engine, audio, metadata, fullscreen, accounts, history, plugins, about, appearance, navigation, information, loudness, phoneCompanion
  var title: String { LT(["影片来源", "添加文件夹", "连接 NAS", "更新影片库", "播放器", "声音输出", "影片识别", "全屏显示", "账号登录", "观看记录", "应用与插件", "使用引导", "外观", "顶部导航", "关于 MacTV", "响度均衡", "手机遥控与输入"][rawValue]) }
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
    "固定局域网地址输入搜索与遥控"
  ][rawValue]) }
  var symbol: String { ["rectangle.stack", "folder.badge.plus", "externaldrive.connected.to.line.below", "arrow.clockwise", "play.rectangle", "speaker.wave.2", "sparkles", "arrow.up.left.and.arrow.down.right", "person.crop.circle", "clock", "square.grid.2x2", "questionmark.circle", "circle.lefthalf.filled", "rectangle.topthird.inset.filled", "info.circle", "waveform.path", "iphone.gen3.radiowaves.left.and.right"][rawValue] }
  static let groupTitles = ["影音控制", "通用设置", "应用设置"]
  static let groups: [[Self]] = [
    [.sources, .scan, .audio, .loudness],
    [.phoneCompanion, .appearance, .fullscreen, .about, .information],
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
  private let symbols = ["play.rectangle", "gearshape", "square.grid.2x2"]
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
      VStack(alignment: .leading, spacing: 16) {
        Text(LT(groups[group - 1])).font(.system(size: 26, weight: .bold)).padding(.bottom, 2)
        VStack(spacing: 2) {
          ForEach(items, id: \.rawValue) { setting in
            TVButton(selected: model.focus.row > 0 && !model.settingsSidebarFocus && model.focus.column == setting.column,
              action: { model.performSetting(setting) }, hover: {
                model.settingsSidebarFocus = false; model.focus.select(row: setting.row, column: setting.column)
              }) {
              HStack(spacing: 16) {
                Image(systemName: setting.symbol).font(.system(size: 21)).frame(width: 30)
                Text(setting.title).font(.system(size: 21, weight: .medium))
                Spacer()
                Text(value(setting)).font(.system(size: 17)).foregroundStyle(.secondary).lineLimit(1)
                Image(systemName: "chevron.right").font(.system(size: 14, weight: .semibold)).foregroundStyle(.tertiary)
              }.padding(.horizontal, 22).frame(height: 70)
            }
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
    default: return ""
    }
  }
}

struct TVAccounts: View {
  @ObservedObject var model: AppModel
  var body: some View {
    let plugins = model.plugins.filter { $0.manifest.authentication != nil }
    ZStack {
      TVPopupBackdrop()
      VStack(alignment: .leading, spacing: 18) {
        HStack {
          Text(L("账号登录")).font(.system(size: 30, weight: .bold))
          Spacer()
          Button { model.accountSettingsVisible = false } label: {
            Image(systemName: "xmark")
              .font(.system(size: 15, weight: .semibold)).foregroundStyle(.secondary)
              .frame(width: 36, height: 36).background(.primary.opacity(0.08), in: Circle())
          }.buttonStyle(.plain).focusable(false).accessibilityLabel(L("关闭"))
        }
        VStack(spacing: 12) {
          ForEach(Array(plugins.enumerated()), id: \.element.id) { index, plugin in
            TVButton(selected: model.accountSettingsIndex == index,
              action: { model.showLogin(plugin) }, hover: { model.accountSettingsIndex = index }) {
              HStack(spacing: 18) {
                if let icon = BrandIcon.image(plugin.id) { Image(nsImage: icon).resizable().scaledToFit().frame(width: 44, height: 44).clipShape(RoundedRectangle(cornerRadius: 11)) }
                Text(plugin.title).font(.system(size: 21, weight: .semibold))
                Spacer()
                Text(model.login.accountTitle(for: plugin)).font(.system(size: 17)).foregroundStyle(.secondary)
                Image(systemName: "chevron.right").font(.system(size: 14, weight: .semibold)).foregroundStyle(.tertiary)
              }.padding(.horizontal, 22).frame(width: 600, height: 74)
                .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
          }
        }
      }.padding(30).tvPopupSurface(radius: 28)
    }
  }
}
