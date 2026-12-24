import MTVCore
import SwiftUI

enum TVNavigationTab: String, CaseIterable {
  case home, library, bilibili, quark, retroarch, extensions, settings
  static let defaults: [Self] = [.home, .library, .bilibili, .extensions, .settings]
  static let customizable: [Self] = [.library, .bilibili, .quark, .retroarch, .extensions]
  var title: String {
    switch self {
    case .home: L("首页")
    case .library: L("影片")
    case .bilibili: L("哔哩哔哩")
    case .quark: L("夸克网盘")
    case .retroarch: "RetroArch"
    case .extensions: L("应用")
    case .settings: L("设置")
    }
  }
  static func normalized(_ values: [String]) -> [Self] {
    let selected = Set(values.compactMap(Self.init(rawValue:)))
    return allCases.filter { $0 == .home || $0 == .settings || selected.contains($0) }
  }
  static func load() -> [Self] {
    guard !CommandLine.arguments.contains("--ui-smoke"),
      let saved = UserDefaults.standard.stringArray(forKey: "mtv.navigation.tabs") else { return defaults }
    return normalized(saved)
  }
}

extension AppModel {
  var navigationItemCount: Int { visibleNavigationTabs.count }
  var visibleNavigationTabs: [TVNavigationTab] {
    navigationTabs.filter { tab in
      if tab == .quark { return plugins.contains { $0.id == "mtv.quark" && $0.isAvailable } }
      if tab == .retroarch { return plugins.contains { $0.id == "mtv.retroarch" && $0.isAvailable } }
      return true
    }
  }
  var activeNavigationTab: TVNavigationTab {
    switch section {
    case .home: .home
    case .library: .library
    case .settings: .settings
    case .extensions: .extensions
    case .bilibili: activePlugin?.id == "mtv.bilibili" ? .bilibili : activePlugin?.id == "mtv.quark" ? .quark : activePlugin?.id == "mtv.retroarch" ? .retroarch : .extensions
    }
  }
  var navigationTabIndex: Int {
    visibleNavigationTabs.firstIndex(of: activeNavigationTab)
      ?? visibleNavigationTabs.firstIndex(of: .extensions) ?? 0
  }
  func setNavigationTab(_ tab: TVNavigationTab, enabled: Bool) {
    guard TVNavigationTab.customizable.contains(tab) else { return }
    let values = enabled ? navigationTabs + [tab] : navigationTabs.filter { $0 != tab }
    navigationTabs = TVNavigationTab.normalized(values.map(\.rawValue))
    if !CommandLine.arguments.contains("--ui-smoke") {
      UserDefaults.standard.set(navigationTabs.map(\.rawValue), forKey: "mtv.navigation.tabs")
    }
    rebuildFocus()
  }
  func handleNavigationCustomization(_ action: InputAction) {
    switch action {
    case .up, .left: navigationCustomizationIndex = max(0, navigationCustomizationIndex - 1)
    case .down, .right: navigationCustomizationIndex = min(TVNavigationTab.customizable.count - 1, navigationCustomizationIndex + 1)
    case .select:
      guard TVNavigationTab.customizable.indices.contains(navigationCustomizationIndex) else { return }
      let tab = TVNavigationTab.customizable[navigationCustomizationIndex]
      setNavigationTab(tab, enabled: !navigationTabs.contains(tab))
    case .home: navigationCustomizationVisible = false; navigate(.home)
    default: break
    }
  }
}

struct TVNavigationPanel: View {
  @ObservedObject var model: AppModel
  var body: some View {
    ZStack {
      TVPopupBackdrop()
      VStack(alignment: .leading, spacing: 18) {
        HStack {
          Text(L("顶部导航")).font(.system(size: 30, weight: .bold))
          Spacer()
          Button { model.navigationCustomizationVisible = false } label: {
            Image(systemName: "xmark")
              .font(.system(size: 15, weight: .semibold)).foregroundStyle(.secondary)
              .frame(width: 36, height: 36).background(.primary.opacity(0.08), in: Circle())
          }.buttonStyle(.plain).focusable(false).accessibilityLabel(L("关闭"))
        }
        VStack(spacing: 10) {
          ForEach(Array(TVNavigationTab.customizable.enumerated()), id: \.element) { index, tab in
            let enabled = model.navigationTabs.contains(tab)
            TVButton(selected: model.navigationCustomizationIndex == index,
              action: { model.navigationCustomizationIndex = index; model.handleNavigationCustomization(.select) },
              hover: { model.navigationCustomizationIndex = index }) {
              HStack {
                Text(tab.title)
                Spacer()
                Image(systemName: enabled ? "checkmark.circle.fill" : "circle")
                  .foregroundStyle(enabled ? .primary : .secondary)
              }.font(.system(size: 20, weight: .medium)).padding(.horizontal, 20).frame(height: 58)
                .background(.primary.opacity(enabled ? 0.1 : 0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
          }
        }
      }.padding(30).frame(width: 560).tvPopupSurface(radius: 28)
    }
  }
}
