import MTVCore
import SwiftUI

enum QuarkSortField: String, CaseIterable, Identifiable {
  case name = "name"
  case date = "date"
  case size = "size"

  var id: String { rawValue }

  var title: String {
    switch self {
    case .name: L("名称")
    case .date: L("修改日期")
    case .size: L("文件大小")
    }
  }

  var symbol: String {
    switch self {
    case .name: "text.alignleft"
    case .date: "clock"
    case .size: "internaldrive"
    }
  }

  var defaultAscending: Bool {
    self == .name
  }

  func serverSortKey(ascending: Bool) -> String {
    switch self {
    case .name: ascending ? "name_asc" : "name_desc"
    case .date: ascending ? "date_asc" : "date_desc"
    case .size: ascending ? "size_asc" : "size_desc"
    }
  }

  static func load() -> (field: Self, ascending: Bool) {
    guard !CommandLine.arguments.contains("--ui-smoke") else { return (.name, true) }
    if let raw = UserDefaults.standard.string(forKey: "mtv.quark.sortField"),
       let field = Self(rawValue: raw) {
      let asc = UserDefaults.standard.object(forKey: "mtv.quark.sortAsc") as? Bool ?? field.defaultAscending
      return (field, asc)
    }
    return (.name, true)
  }
}

struct ContextSidebarItem: Identifiable {
  let id: String
  let title: String
  let subtitle: String?
  let symbol: String
  let isActive: Bool
  let badge: String?
  let action: () -> Void
}

struct ContextSidebarSection: Identifiable {
  let id: String
  let title: String
  let items: [ContextSidebarItem]
}

extension AppModel {
  var appPlugins: [PluginRecord] {
    plugins.filter { $0.id != "mtv.bilibili" && $0.id != "mtv.quark" }
  }

  var appPluginRows: [[PluginRecord]] {
    let entries = appPlugins
    return stride(from: 0, to: entries.count, by: 6).map {
      Array(entries[$0..<min($0 + 6, entries.count)])
    }
  }

  var installedAppFocusOffset: Int { 1 + appPluginRows.count }

  var hasContextSidebar: Bool {
    if section == .library { return true }
    if section == .bilibili, let id = activePlugin?.id {
      return ["mtv.bilibili", "mtv.quark", "mtv.retroarch", "mtv.moonlight", "mtv.iptv", "mtv.youtube", "mtv.netease"].contains(id)
    }
    return false
  }

  var contextSidebarTitle: String {
    if section == .library { return L("影片") }
    if activePlugin?.id == "mtv.bilibili" { return L("哔哩哔哩") }
    if activePlugin?.id == "mtv.quark" { return L("夸克网盘") }
    if activePlugin?.id == "mtv.retroarch" { return "RetroArch" }
    if activePlugin?.id == "mtv.moonlight" { return L("Moonlight 串流") }
    if activePlugin?.id == "mtv.iptv" { return L("电视直播") }
    if activePlugin?.id == "mtv.youtube" { return "YouTube" }
    if activePlugin?.id == "mtv.netease" { return L("网易云音乐") }
    return moduleTitle
  }

  var contextSidebarStatusLabel: String {
    if section == .library {
      if !search.isEmpty { return L("搜索：") + search }
      let kindTitle = libraryBrowseOptions.kind.title
      let orderTitle = libraryBrowseOptions.orderSummary
      return libraryBrowseOptions.kind == .all ? orderTitle : "\(kindTitle) · \(orderTitle)"
    }
    if activePlugin?.id == "mtv.bilibili" {
      if bilibiliChannel == .search && !search.isEmpty {
        return L("搜索：") + search
      }
      return LT(bilibiliChannel.title)
    }
    if activePlugin?.id == "mtv.quark" {
      return quarkSortField.title + " " + (quarkSortAscending ? "↑" : "↓")
    }
    if activePlugin?.id == "mtv.retroarch" {
      if !search.isEmpty { return L("搜索：") + search }
      return retroArchSelectedSystem.isEmpty ? L("全部主机") : retroArchSelectedSystem
    }
    if activePlugin?.id == "mtv.moonlight" {
      let hostLabel = moonlightSelectedHost.isEmpty ? L("未选择主机") : moonlightSelectedHost
      return "\(hostLabel) · \(moonlightQuality.title)"
    }
    if activePlugin?.id == "mtv.iptv" {
      if !search.isEmpty { return L("搜索：") + search }
      return iptvSelectedGroup.isEmpty ? L("全部频道") : iptvSelectedGroup
    }
    if activePlugin?.id == "mtv.youtube" {
      if !search.isEmpty { return L("搜索：") + search }
      return youtubeFeed.title
    }
    if activePlugin?.id == "mtv.netease" {
      if !search.isEmpty { return L("搜索：") + search }
      if neteasePersonalFeed == "daily" { return L("每日推荐") }
      if neteasePersonalFeed == "liked" { return L("我喜欢的音乐") }
      return neteaseChart.title
    }
    return moduleTitle
  }

  func selectQuarkSortField(_ field: QuarkSortField) {
    if quarkSortField == field {
      quarkSortAscending.toggle()
    } else {
      quarkSortField = field
      quarkSortAscending = field.defaultAscending
    }
    if !CommandLine.arguments.contains("--ui-smoke") {
      UserDefaults.standard.set(quarkSortField.rawValue, forKey: "mtv.quark.sortField")
      UserDefaults.standard.set(quarkSortAscending, forKey: "mtv.quark.sortAsc")
    }
    if activePlugin?.id == "mtv.quark" {
      focusFirstModuleItemOnLoad = true
      loadModule()
    }
  }

  var contextSidebarSections: [ContextSidebarSection] {
    if section == .library {
      return librarySidebarSections
    }
    if activePlugin?.id == "mtv.bilibili" {
      return bilibiliSidebarSections
    }
    if activePlugin?.id == "mtv.quark" {
      return quarkSidebarSections
    }
    if activePlugin?.id == "mtv.retroarch" {
      return retroArchSidebarSections
    }
    if activePlugin?.id == "mtv.moonlight" {
      return moonlightSidebarSections
    }
    if activePlugin?.id == "mtv.iptv" {
      return iptvSidebarSections
    }
    if activePlugin?.id == "mtv.youtube" {
      return youtubeSidebarSections
    }
    if activePlugin?.id == "mtv.netease" {
      return neteaseSidebarSections
    }
    return []
  }

  var contextSidebarFlatItems: [ContextSidebarItem] {
    contextSidebarSections.flatMap(\.items)
  }

  private var librarySidebarSections: [ContextSidebarSection] {
    var searchItems: [ContextSidebarItem] = [
      ContextSidebarItem(
        id: "lib.search",
        title: L("搜索影片"),
        subtitle: search.isEmpty ? nil : search,
        symbol: "magnifyingglass",
        isActive: !search.isEmpty,
        badge: nil
      ) { [weak self] in
        guard let self else { return }
        self.closeContextSidebar(restoreFocus: false)
        if !self.hasLibrarySource { self.presentSourceSetup() } else { self.showKeyboard() }
      }
    ]
    if !search.isEmpty {
      searchItems.append(
        ContextSidebarItem(
          id: "lib.clearSearch",
          title: L("清除搜索"),
          subtitle: nil,
          symbol: "xmark.circle",
          isActive: false,
          badge: nil
        ) { [weak self] in
          guard let self else { return }
          self.search = ""
          self.rootBrowseCache = nil
          self.rebuildFocus()
          self.closeContextSidebar(restoreFocus: false)
          if !self.visibleItems.isEmpty { self.focus.select(row: self.mediaFocusOffset, column: 0) }
        }
      )
    }

    let visibleKinds: [LibraryBrowseKind] = [.all, .movies, .series, .extras]
    let kindItems: [ContextSidebarItem] = visibleKinds.map { kind in
      let active = libraryBrowseOptions.kind == kind
      let symbol: String
      switch kind {
      case .all: symbol = "square.grid.2x2"
      case .movies: symbol = "film"
      case .series: symbol = "tv"
      case .extras: symbol = "tray.full"
      }
      return ContextSidebarItem(
        id: "lib.kind.\(kind.rawValue)",
        title: kind.title,
        subtitle: nil,
        symbol: symbol,
        isActive: active,
        badge: nil
      ) { [weak self] in
        guard let self else { return }
        var opts = self.libraryBrowseOptions
        opts.kind = kind
        self.applyLibraryBrowse(opts)
        self.closeContextSidebar(restoreFocus: false)
        if !self.visibleItems.isEmpty { self.focus.select(row: self.mediaFocusOffset, column: 0) }
      }
    }

    let sortItems: [ContextSidebarItem] = LibraryBrowseOrder.allCases.map { order in
      let active = libraryBrowseOptions.order == order
      let arrow: String?
      if active {
        let ascending = order == .title ? !libraryBrowseOptions.reversed : libraryBrowseOptions.reversed
        arrow = ascending ? "↑" : "↓"
      } else {
        arrow = nil
      }
      let symbol: String
      switch order {
      case .lastWatched: symbol = "clock"
      case .addedDate: symbol = "sparkles"
      case .title: symbol = "text.alignleft"
      case .year: symbol = "calendar"
      }
      return ContextSidebarItem(
        id: "lib.sort.\(order.rawValue)",
        title: order.title,
        subtitle: nil,
        symbol: symbol,
        isActive: active,
        badge: arrow
      ) { [weak self] in
        guard let self else { return }
        var opts = self.libraryBrowseOptions
        if opts.order == order {
          opts.reversed.toggle()
        } else {
          opts.order = order
          opts.reversed = false
        }
        self.applyLibraryBrowse(opts)
        self.closeContextSidebar(restoreFocus: false)
        if !self.visibleItems.isEmpty { self.focus.select(row: self.mediaFocusOffset, column: 0) }
      }
    }

    var manageItems: [ContextSidebarItem] = []
    if needsSMBReconnect {
      manageItems.append(
        ContextSidebarItem(
          id: "lib.reconnectSMB",
          title: L("重新连接 NAS"),
          subtitle: nil,
          symbol: "externaldrive.connected.to.line.below",
          isActive: false,
          badge: nil
        ) { [weak self] in
          guard let self else { return }
          self.closeContextSidebar(restoreFocus: false)
          self.reconnectSMB()
        }
      )
    }
    if !libraryPath.isEmpty, let series = libraryPath.first {
      manageItems.append(
        ContextSidebarItem(
          id: "lib.matchMetadata",
          title: L("匹配信息"),
          subtitle: series.title,
          symbol: "wand.and.stars",
          isActive: false,
          badge: nil
        ) { [weak self] in
          guard let self else { return }
          self.closeContextSidebar(restoreFocus: false)
          self.metadata.present(series)
        }
      )
    }
    manageItems.append(
      ContextSidebarItem(
        id: "lib.sources",
        title: L("媒体来源"),
        subtitle: nil,
        symbol: "rectangle.stack",
        isActive: false,
        badge: nil
      ) { [weak self] in
        guard let self else { return }
        self.closeContextSidebar(restoreFocus: false)
        self.presentSavedSources()
      }
    )
    manageItems.append(
      ContextSidebarItem(
        id: "lib.rescan",
        title: L("重新扫描"),
        subtitle: nil,
        symbol: "arrow.clockwise",
        isActive: false,
        badge: nil
      ) { [weak self] in
        guard let self else { return }
        self.closeContextSidebar(restoreFocus: true)
        self.scanLibrary(showFailure: true, forceFull: true)
      }
    )

    var sections = [
      ContextSidebarSection(id: "lib.s.search", title: L("搜索"), items: searchItems),
    ]
    if libraryPath.isEmpty {
      sections.append(ContextSidebarSection(id: "lib.s.kind", title: L("筛选"), items: kindItems))
      sections.append(ContextSidebarSection(id: "lib.s.sort", title: L("排序"), items: sortItems))
    }
    sections.append(ContextSidebarSection(id: "lib.s.manage", title: L("管理"), items: manageItems))
    return sections
  }

  private var bilibiliSidebarSections: [ContextSidebarSection] {
    let channelOrder: [(BilibiliChannel, String)] = [
      (.home, "sparkles"),
      (.popular, "flame"),
      (.ranking, "chart.bar.fill"),
      (.dynamic, "bell.badge"),
      (.favorites, "star.fill"),
      (.watchLater, "clock.arrow.circlepath"),
    ]
    let channelItems: [ContextSidebarItem] = channelOrder.map { channel, symbol in
      let active = bilibiliChannel == channel && search.isEmpty
      return ContextSidebarItem(
        id: "bili.ch.\(channel.rawValue)",
        title: LT(channel.title),
        subtitle: nil,
        symbol: symbol,
        isActive: active,
        badge: nil
      ) { [weak self] in
        guard let self else { return }
        self.closeContextSidebar(restoreFocus: false)
        if let idx = BilibiliChannel.allCases.firstIndex(of: channel) {
          self.focusFirstModuleItemOnLoad = true
          self.selectBilibiliChannel(at: idx, openSearchIfEmpty: false)
          if !self.visibleItems.isEmpty { self.focus.select(row: self.mediaFocusOffset, column: 0) }
        }
      }
    }

    var toolItems: [ContextSidebarItem] = [
      ContextSidebarItem(
        id: "bili.search",
        title: L("搜索视频"),
        subtitle: (bilibiliChannel == .search && !search.isEmpty) ? search : nil,
        symbol: "magnifyingglass",
        isActive: bilibiliChannel == .search && !search.isEmpty,
        badge: nil
      ) { [weak self] in
        guard let self else { return }
        self.closeContextSidebar(restoreFocus: false)
        self.bilibiliChannel = .search
        self.showKeyboard()
      }
    ]
    if bilibiliChannel == .search && !search.isEmpty {
      toolItems.append(
        ContextSidebarItem(
          id: "bili.clearSearch",
          title: L("清除搜索"),
          subtitle: nil,
          symbol: "xmark.circle",
          isActive: false,
          badge: nil
        ) { [weak self] in
          guard let self else { return }
          self.closeContextSidebar(restoreFocus: false)
          self.search = ""
          if let idx = BilibiliChannel.allCases.firstIndex(of: .home) {
            self.focusFirstModuleItemOnLoad = true
            self.selectBilibiliChannel(at: idx, openSearchIfEmpty: false)
          }
        }
      )
    }
    if moduleSupportsLookup {
      toolItems.append(
        ContextSidebarItem(
          id: "bili.lookup",
          title: L("视频号直达"),
          subtitle: "BV / AV",
          symbol: "link",
          isActive: false,
          badge: nil
        ) { [weak self] in
          guard let self else { return }
          self.closeContextSidebar(restoreFocus: false)
          self.showModuleLookup()
        }
      )
    }
    toolItems.append(
      ContextSidebarItem(
        id: "bili.refresh",
        title: L("刷新列表"),
        subtitle: nil,
        symbol: "arrow.clockwise",
        isActive: false,
        badge: nil
      ) { [weak self] in
        guard let self else { return }
        self.closeContextSidebar(restoreFocus: false)
        self.focusFirstModuleItemOnLoad = true
        if self.bilibiliChannel == .search && !self.search.isEmpty {
          self.loadModule(action: "search", input: ["query": self.search])
        } else {
          self.loadModule()
        }
      }
    )

    var sections = [
      ContextSidebarSection(id: "bili.s.channels", title: L("频道"), items: channelItems),
      ContextSidebarSection(id: "bili.s.tools", title: L("工具"), items: toolItems),
    ]
    if let plugin = activePlugin, plugin.manifest.authentication != nil {
      let accountItem = ContextSidebarItem(
        id: "bili.account",
        title: login.accountTitle(for: plugin),
        subtitle: L("管理哔哩哔哩账号"),
        symbol: "person.crop.circle",
        isActive: false,
        badge: nil
      ) { [weak self] in
        guard let self else { return }
        self.closeContextSidebar(restoreFocus: false)
        self.showLogin(plugin)
      }
      sections.append(ContextSidebarSection(id: "bili.s.account", title: L("账号"), items: [accountItem]))
    }
    return sections
  }

  private var quarkSidebarSections: [ContextSidebarSection] {
    let sortItems: [ContextSidebarItem] = QuarkSortField.allCases.map { field in
      let active = quarkSortField == field
      let arrow = active ? (quarkSortAscending ? "↑" : "↓") : nil
      return ContextSidebarItem(
        id: "quark.sort.\(field.rawValue)",
        title: field.title,
        subtitle: nil,
        symbol: field.symbol,
        isActive: active,
        badge: arrow
      ) { [weak self] in
        guard let self else { return }
        self.closeContextSidebar(restoreFocus: false)
        self.selectQuarkSortField(field)
      }
    }

    var actionItems: [ContextSidebarItem] = [
      ContextSidebarItem(
        id: "quark.refresh",
        title: L("刷新目录"),
        subtitle: nil,
        symbol: "arrow.clockwise",
        isActive: false,
        badge: nil
      ) { [weak self] in
        guard let self else { return }
        self.closeContextSidebar(restoreFocus: false)
        self.focusFirstModuleItemOnLoad = true
        self.loadModule()
      }
    ]
    if !modulePath.isEmpty {
      actionItems.append(
        ContextSidebarItem(
          id: "quark.up",
          title: L("返回上一级"),
          subtitle: nil,
          symbol: "arrow.uturn.backward",
          isActive: false,
          badge: nil
        ) { [weak self] in
          guard let self else { return }
          self.closeContextSidebar(restoreFocus: false)
          _ = self.backModuleFolder()
        }
      )
      actionItems.append(
        ContextSidebarItem(
          id: "quark.root",
          title: L("返回根目录"),
          subtitle: nil,
          symbol: "house",
          isActive: false,
          badge: nil
        ) { [weak self] in
          guard let self else { return }
          self.closeContextSidebar(restoreFocus: false)
          self.modulePath = []
          self.moduleHistory = []
          self.focusFirstModuleItemOnLoad = true
          self.loadModule()
        }
      )
    }

    var sections = [
      ContextSidebarSection(id: "quark.s.sort", title: L("排序"), items: sortItems),
      ContextSidebarSection(id: "quark.s.actions", title: L("目录"), items: actionItems),
    ]
    if let plugin = activePlugin, plugin.manifest.authentication != nil {
      let accountItem = ContextSidebarItem(
        id: "quark.account",
        title: login.accountTitle(for: plugin),
        subtitle: L("管理夸克网盘账号"),
        symbol: "person.crop.circle",
        isActive: false,
        badge: nil
      ) { [weak self] in
        guard let self else { return }
        self.closeContextSidebar(restoreFocus: false)
        self.showLogin(plugin)
      }
      sections.append(ContextSidebarSection(id: "quark.s.account", title: L("账号"), items: [accountItem]))
    }
    return sections
  }

  private var retroArchSidebarSections: [ContextSidebarSection] {
    let sysItems: [ContextSidebarItem] = retroArchSystems.map { sys in
      let title = sys.isEmpty ? L("全部主机") : sys
      return ContextSidebarItem(
        id: "ra.sys.\(sys)",
        title: title,
        subtitle: nil,
        symbol: sys.isEmpty ? "gamecontroller.fill" : "cpu",
        isActive: retroArchSelectedSystem == sys,
        badge: nil
      ) { [weak self] in
        guard let self else { return }
        self.closeContextSidebar(restoreFocus: false)
        self.selectRetroArchSystem(sys)
        if !self.visibleItems.isEmpty { self.focus.select(row: self.mediaFocusOffset, column: 0) }
      }
    }

    var actionItems: [ContextSidebarItem] = [
      ContextSidebarItem(
        id: "ra.search",
        title: L("搜索游戏"),
        subtitle: search.isEmpty ? nil : search,
        symbol: "magnifyingglass",
        isActive: !search.isEmpty,
        badge: nil
      ) { [weak self] in
        guard let self else { return }
        self.closeContextSidebar(restoreFocus: false)
        self.showKeyboard()
      },
      ContextSidebarItem(
        id: "ra.refresh",
        title: L("刷新游戏库"),
        subtitle: nil,
        symbol: "arrow.clockwise",
        isActive: false,
        badge: nil
      ) { [weak self] in
        guard let self else { return }
        self.closeContextSidebar(restoreFocus: false)
        self.loadRetroArch(query: self.search)
      },
      ContextSidebarItem(
        id: "ra.roms",
        title: L("ROM 目录"),
        subtitle: nil,
        symbol: "folder.badge.plus",
        isActive: false,
        badge: nil
      ) { [weak self] in
        guard let self else { return }
        self.closeContextSidebar(restoreFocus: false)
        self.presentRetroArchROMFolderPicker()
      },
      ContextSidebarItem(
        id: "ra.open",
        title: L("打开 RetroArch"),
        subtitle: nil,
        symbol: "arrow.up.forward.app",
        isActive: false,
        badge: nil
      ) { [weak self] in
        guard let self else { return }
        self.closeContextSidebar(restoreFocus: false)
        self.openRetroArchApp()
      },
    ]
    if !search.isEmpty {
      actionItems.insert(
        ContextSidebarItem(
          id: "ra.clearSearch",
          title: L("清除搜索"),
          subtitle: nil,
          symbol: "xmark.circle",
          isActive: false,
          badge: nil
        ) { [weak self] in
          guard let self else { return }
          self.closeContextSidebar(restoreFocus: false)
          self.search = ""
          self.loadRetroArch(query: "")
        },
        at: 1
      )
    }

    return [
      ContextSidebarSection(id: "ra.s.sys", title: L("游戏主机"), items: sysItems),
      ContextSidebarSection(id: "ra.s.actions", title: L("操作"), items: actionItems),
    ]
  }

  private var moonlightSidebarSections: [ContextSidebarSection] {
    var hostItems: [ContextSidebarItem] = moonlightHosts.map { host in
      ContextSidebarItem(
        id: "ml.host.\(host.id)",
        title: host.name,
        subtitle: host.name == host.host ? nil : host.host,
        symbol: "desktopcomputer",
        isActive: moonlightSelectedHost.caseInsensitiveCompare(host.host) == .orderedSame,
        badge: nil
      ) { [weak self] in
        guard let self else { return }
        self.closeContextSidebar(restoreFocus: false)
        self.selectMoonlightHost(host.host)
      }
    }
    hostItems.append(
      ContextSidebarItem(
        id: "ml.addHost",
        title: L("添加串流主机 IP"),
        subtitle: nil,
        symbol: "plus.circle",
        isActive: false,
        badge: nil
      ) { [weak self] in
        guard let self else { return }
        self.closeContextSidebar(restoreFocus: false)
        self.presentMoonlightHostInput()
      }
    )
    if !moonlightSelectedHost.isEmpty {
      let hostToRemove = moonlightSelectedHost
      hostItems.append(
        ContextSidebarItem(
          id: "ml.removeHost",
          title: L("移除当前主机"),
          subtitle: hostToRemove,
          symbol: "trash",
          isActive: false,
          badge: nil
        ) { [weak self] in
          guard let self else { return }
          self.closeContextSidebar(restoreFocus: false)
          self.removeMoonlightHost(hostToRemove)
        }
      )
    }

    let qualityItems: [ContextSidebarItem] = MoonlightQualityPreset.allCases.map { preset in
      ContextSidebarItem(
        id: "ml.q.\(preset.rawValue)",
        title: preset.title,
        subtitle: nil,
        symbol: "sparkles.tv",
        isActive: moonlightQuality == preset,
        badge: nil
      ) { [weak self] in
        guard let self else { return }
        self.closeContextSidebar(restoreFocus: false)
        self.setMoonlightQuality(preset)
      }
    }

    let actionItems: [ContextSidebarItem] = [
      ContextSidebarItem(
        id: "ml.refresh",
        title: L("刷新游戏列表"),
        subtitle: nil,
        symbol: "arrow.clockwise",
        isActive: false,
        badge: nil
      ) { [weak self] in
        guard let self else { return }
        self.closeContextSidebar(restoreFocus: false)
        self.loadMoonlight()
      },
      ContextSidebarItem(
        id: "ml.openApp",
        title: L("打开 Moonlight 客户端"),
        subtitle: L("配对新主机 / 高级设置"),
        symbol: "arrow.up.forward.app",
        isActive: false,
        badge: nil
      ) { [weak self] in
        guard let self else { return }
        self.closeContextSidebar(restoreFocus: false)
        self.openMoonlightClient()
      },
    ]

    return [
      ContextSidebarSection(id: "ml.s.hosts", title: L("串流主机"), items: hostItems),
      ContextSidebarSection(id: "ml.s.quality", title: L("画质与帧率"), items: qualityItems),
      ContextSidebarSection(id: "ml.s.actions", title: L("操作"), items: actionItems),
    ]
  }

  private var iptvSidebarSections: [ContextSidebarSection] {
    var toolItems: [ContextSidebarItem] = [
      ContextSidebarItem(
        id: "iptv.search",
        title: L("搜索频道"),
        subtitle: search.isEmpty ? nil : search,
        symbol: "magnifyingglass",
        isActive: !search.isEmpty,
        badge: nil
      ) { [weak self] in
        guard let self else { return }
        self.closeContextSidebar(restoreFocus: false)
        self.showKeyboard()
      }
    ]
    if !search.isEmpty {
      toolItems.append(
        ContextSidebarItem(
          id: "iptv.clearSearch",
          title: L("清除搜索"),
          subtitle: nil,
          symbol: "xmark.circle",
          isActive: false,
          badge: nil
        ) { [weak self] in
          guard let self else { return }
          self.closeContextSidebar(restoreFocus: false)
          self.search = ""
          self.applyIPTVFilter(query: "")
        }
      )
    }

    let recentPrefix = iptvRecentTitles.isEmpty ? [] : ["__recent__"]
    let allGroups = [""] + recentPrefix + IPTVPlaylist.groups(in: iptvChannels).prefix(18)
    let groupItems: [ContextSidebarItem] = allGroups.map { grp in
      let title = grp.isEmpty ? L("全部频道") : (grp == "__recent__" ? L("最近观看") : grp)
      let sym = grp.isEmpty ? "tv" : (grp == "__recent__" ? "clock.arrow.circlepath" : "rectangle.stack")
      return ContextSidebarItem(
        id: "iptv.grp.\(grp)",
        title: title,
        subtitle: nil,
        symbol: sym,
        isActive: iptvSelectedGroup == grp,
        badge: nil
      ) { [weak self] in
        guard let self else { return }
        self.closeContextSidebar(restoreFocus: false)
        self.selectIPTVGroup(grp)
      }
    }

    var sourceItems: [ContextSidebarItem] = iptvSources.map { src in
      ContextSidebarItem(
        id: "iptv.src.\(src.id)",
        title: src.name,
        subtitle: nil,
        symbol: "antenna.radiowaves.left.and.right",
        isActive: iptvSelectedSourceID == src.id,
        badge: nil
      ) { [weak self] in
        guard let self else { return }
        self.closeContextSidebar(restoreFocus: false)
        self.selectIPTVSource(src.id)
      }
    }
    sourceItems.append(
      ContextSidebarItem(
        id: "iptv.addSource",
        title: L("添加自定义 M3U 源"),
        subtitle: nil,
        symbol: "plus.circle",
        isActive: false,
        badge: nil
      ) { [weak self] in
        guard let self else { return }
        self.closeContextSidebar(restoreFocus: false)
        self.presentIPTVSourceInput()
      }
    )
    if let activeCustom = iptvSources.first(where: { $0.id == iptvSelectedSourceID && !$0.isBuiltIn }) {
      sourceItems.append(
        ContextSidebarItem(
          id: "iptv.removeSource",
          title: L("移除当前自定义源"),
          subtitle: activeCustom.name,
          symbol: "trash",
          isActive: false,
          badge: nil
        ) { [weak self] in
          guard let self else { return }
          self.closeContextSidebar(restoreFocus: false)
          self.removeCustomIPTVSource(activeCustom.id)
        }
      )
    }
    sourceItems.append(
      ContextSidebarItem(
        id: "iptv.refresh",
        title: L("刷新频道列表"),
        subtitle: nil,
        symbol: "arrow.clockwise",
        isActive: false,
        badge: nil
      ) { [weak self] in
        guard let self else { return }
        self.closeContextSidebar(restoreFocus: false)
        self.loadIPTV(query: self.search, forceRefresh: true)
      }
    )

    return [
      ContextSidebarSection(id: "iptv.s.tools", title: L("搜索"), items: toolItems),
      ContextSidebarSection(id: "iptv.s.groups", title: L("频道分组"), items: groupItems),
      ContextSidebarSection(id: "iptv.s.sources", title: L("直播源"), items: sourceItems),
    ]
  }

  private var youtubeSidebarSections: [ContextSidebarSection] {
    let feedItems: [ContextSidebarItem] = YouTubeChannelFeed.allCases.map { feed in
      ContextSidebarItem(
        id: "yt.feed.\(feed.rawValue)",
        title: feed.title,
        subtitle: nil,
        symbol: feed.symbol,
        isActive: search.isEmpty && youtubeFeed == feed,
        badge: nil
      ) { [weak self] in
        guard let self else { return }
        self.closeContextSidebar(restoreFocus: false)
        self.selectYouTubeFeed(feed)
      }
    }

    var toolItems: [ContextSidebarItem] = [
      ContextSidebarItem(
        id: "yt.search",
        title: L("搜索 YouTube"),
        subtitle: search.isEmpty ? nil : search,
        symbol: "magnifyingglass",
        isActive: !search.isEmpty,
        badge: nil
      ) { [weak self] in
        guard let self else { return }
        self.closeContextSidebar(restoreFocus: false)
        self.showKeyboard()
      }
    ]
    if !search.isEmpty {
      toolItems.append(
        ContextSidebarItem(
          id: "yt.clearSearch",
          title: L("清除搜索"),
          subtitle: nil,
          symbol: "xmark.circle",
          isActive: false,
          badge: nil
        ) { [weak self] in
          guard let self else { return }
          self.closeContextSidebar(restoreFocus: false)
          self.search = ""
          self.loadYouTube()
        }
      )
    }
    toolItems.append(
      ContextSidebarItem(
        id: "yt.refresh",
        title: L("刷新列表"),
        subtitle: nil,
        symbol: "arrow.clockwise",
        isActive: false,
        badge: nil
      ) { [weak self] in
        guard let self else { return }
        self.closeContextSidebar(restoreFocus: false)
        self.loadYouTube(query: self.search)
      }
    )

    var sections = [
      ContextSidebarSection(id: "yt.s.feeds", title: L("频道"), items: feedItems),
      ContextSidebarSection(id: "yt.s.tools", title: L("工具"), items: toolItems),
    ]
    if let plugin = activePlugin {
      let signedIn = login.savedSessions.contains(plugin.id) || YouTubeService.isSignedIn()
      let acctItem = ContextSidebarItem(
        id: "yt.account",
        title: signedIn ? L("已登录 · Chrome") : L("从 Chrome 导入登录"),
        subtitle: signedIn ? L("管理 YouTube 账号") : L("解锁账号推荐与订阅流"),
        symbol: "person.crop.circle",
        isActive: signedIn,
        badge: nil
      ) { [weak self] in
        guard let self else { return }
        self.closeContextSidebar(restoreFocus: false)
        self.showLogin(plugin)
      }
      sections.append(ContextSidebarSection(id: "yt.s.account", title: L("账号"), items: [acctItem]))
    }
    return sections
  }

  private var neteaseSidebarSections: [ContextSidebarSection] {
    let neSignedIn = login.savedSessions.contains("mtv.netease") || NetEaseMusicService.isSignedIn()
    var personalItems: [ContextSidebarItem] = []
    if neSignedIn {
      personalItems.append(
        ContextSidebarItem(
          id: "ne.personal.daily",
          title: L("每日推荐"),
          subtitle: nil,
          symbol: "sun.max.fill",
          isActive: search.isEmpty && neteasePersonalFeed == "daily",
          badge: nil
        ) { [weak self] in
          guard let self else { return }
          self.closeContextSidebar(restoreFocus: false)
          self.selectNetEasePersonalFeed("daily")
        }
      )
      personalItems.append(
        ContextSidebarItem(
          id: "ne.personal.liked",
          title: L("我喜欢的音乐"),
          subtitle: nil,
          symbol: "heart.fill",
          isActive: search.isEmpty && neteasePersonalFeed == "liked",
          badge: nil
        ) { [weak self] in
          guard let self else { return }
          self.closeContextSidebar(restoreFocus: false)
          self.selectNetEasePersonalFeed("liked")
        }
      )
    }

    let chartItems: [ContextSidebarItem] = NetEaseChart.allCases.map { chart in
      ContextSidebarItem(
        id: "ne.chart.\(chart.rawValue)",
        title: chart.title,
        subtitle: nil,
        symbol: chart.symbol,
        isActive: search.isEmpty && neteasePersonalFeed.isEmpty && neteaseChart == chart,
        badge: nil
      ) { [weak self] in
        guard let self else { return }
        self.closeContextSidebar(restoreFocus: false)
        self.selectNetEaseChart(chart)
      }
    }

    var toolItems: [ContextSidebarItem] = [
      ContextSidebarItem(
        id: "ne.search",
        title: L("搜索歌曲 / 歌手"),
        subtitle: search.isEmpty ? nil : search,
        symbol: "magnifyingglass",
        isActive: !search.isEmpty,
        badge: nil
      ) { [weak self] in
        guard let self else { return }
        self.closeContextSidebar(restoreFocus: false)
        self.showKeyboard()
      }
    ]
    if !search.isEmpty {
      toolItems.append(
        ContextSidebarItem(
          id: "ne.clearSearch",
          title: L("清除搜索"),
          subtitle: nil,
          symbol: "xmark.circle",
          isActive: false,
          badge: nil
        ) { [weak self] in
          guard let self else { return }
          self.closeContextSidebar(restoreFocus: false)
          self.search = ""
          self.loadNetEase()
        }
      )
    }
    toolItems.append(
      ContextSidebarItem(
        id: "ne.freeOnly",
        title: L("仅看可直听"),
        subtitle: neteaseFreeOnly ? L("已隐藏 VIP 曲目") : L("自动跳过 VIP 曲目"),
        symbol: neteaseFreeOnly ? "checkmark.circle.fill" : "music.note.list",
        isActive: neteaseFreeOnly,
        badge: nil
      ) { [weak self] in
        guard let self else { return }
        self.closeContextSidebar(restoreFocus: false)
        self.toggleNetEaseFreeOnly()
      }
    )
    toolItems.append(
      ContextSidebarItem(
        id: "ne.refresh",
        title: L("刷新榜单"),
        subtitle: nil,
        symbol: "arrow.clockwise",
        isActive: false,
        badge: nil
      ) { [weak self] in
        guard let self else { return }
        self.closeContextSidebar(restoreFocus: false)
        self.loadNetEase(query: self.search)
      }
    )

    var sections: [ContextSidebarSection] = []
    if !personalItems.isEmpty {
      sections.append(ContextSidebarSection(id: "ne.s.personal", title: L("我的音乐"), items: personalItems))
    }
    sections.append(ContextSidebarSection(id: "ne.s.charts", title: L("网易云榜单"), items: chartItems))
    sections.append(ContextSidebarSection(id: "ne.s.tools", title: L("工具"), items: toolItems))
    if let plugin = activePlugin {
      let nick = NetEaseMusicService.savedNickname()
      let acctItem = ContextSidebarItem(
        id: "ne.account",
        title: neSignedIn ? (nick ?? L("已登录")) : L("扫码登录"),
        subtitle: neSignedIn ? L("管理网易云音乐账号") : L("解锁每日推荐、歌单与 VIP"),
        symbol: "person.crop.circle",
        isActive: neSignedIn,
        badge: nil
      ) { [weak self] in
        guard let self else { return }
        self.closeContextSidebar(restoreFocus: false)
        self.showLogin(plugin)
      }
      sections.append(ContextSidebarSection(id: "ne.s.account", title: L("账号"), items: [acctItem]))
    }
    return sections
  }

  func openContextSidebar() {
    guard hasContextSidebar else { return }
    let items = contextSidebarFlatItems
    guard !items.isEmpty else { return }
    contextSidebarReturnFocus = (focus.row, focus.column)
    if let activeIdx = items.firstIndex(where: \.isActive) {
      contextSidebarIndex = activeIdx
    } else {
      contextSidebarIndex = 0
    }
    contextSidebarVisible = true
  }

  func closeContextSidebar(restoreFocus: Bool) {
    guard contextSidebarVisible else { return }
    contextSidebarVisible = false
    if restoreFocus, let saved = contextSidebarReturnFocus {
      focus.select(row: saved.row, column: saved.column)
    }
    contextSidebarReturnFocus = nil
  }

  func handleContextSidebar(_ action: InputAction) {
    let items = contextSidebarFlatItems
    guard !items.isEmpty else {
      closeContextSidebar(restoreFocus: true)
      return
    }
    switch action {
    case .up:
      contextSidebarIndex = max(0, contextSidebarIndex - 1)
    case .down:
      contextSidebarIndex = min(items.count - 1, contextSidebarIndex + 1)
    case .right, .back, .menu:
      closeContextSidebar(restoreFocus: true)
    case .home:
      closeContextSidebar(restoreFocus: false)
      navigate(.home)
    case .select:
      let idx = min(max(0, contextSidebarIndex), items.count - 1)
      items[idx].action()
    default:
      break
    }
  }
}

struct ContextSidebarHintBar: View {
  @ObservedObject var model: AppModel

  var body: some View {
    HStack(spacing: 12) {
      Button {
        model.openContextSidebar()
      } label: {
        HStack(spacing: 8) {
          Image(systemName: "chevron.left")
            .font(.system(size: 12, weight: .bold))
            .foregroundStyle(.secondary)
          Text(model.contextSidebarStatusLabel)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.primary)
            .lineLimit(1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(.primary.opacity(0.08), in: Capsule())
      }
      .buttonStyle(.plain)
      .focusable(false)

      if model.section == .library && !model.libraryPath.isEmpty {
        Text(model.libraryPath.map(\.title).joined(separator: "  ›  "))
          .font(.system(size: 15, weight: .medium))
          .foregroundStyle(.secondary)
          .lineLimit(1)
      } else if model.section == .bilibili && !model.modulePath.isEmpty {
        Text(model.modulePath.map(\.title).joined(separator: "  ›  "))
          .font(.system(size: 15, weight: .medium))
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }

      Spacer(minLength: 8)

      if model.section == .library {
        Text(L("\(model.visibleItems.count) 项"))
          .font(.system(size: 13, weight: .medium))
          .foregroundStyle(.secondary.opacity(0.75))
          .lineLimit(1)
      }
    }
  }
}

struct LeftContextSidebar: View {
  @ObservedObject var model: AppModel
  @Environment(\.colorScheme) private var colorScheme

  private var isDark: Bool { colorScheme == .dark }

  private var scrim: some View {
    LinearGradient(
      colors: [.black.opacity(isDark ? 0.72 : 0.34), .black.opacity(isDark ? 0.32 : 0.12), .clear, .clear],
      startPoint: .leading,
      endPoint: .trailing
    )
    .ignoresSafeArea()
    .contentShape(Rectangle())
    .onTapGesture {
      model.closeContextSidebar(restoreFocus: true)
    }
  }

  private var header: some View {
    HStack(alignment: .firstTextBaseline, spacing: 10) {
      Image(systemName: "sidebar.left")
        .font(.system(size: 18, weight: .bold))
        .foregroundStyle(isDark ? Color.white.opacity(0.85) : Color.black.opacity(0.75))
      Text(model.contextSidebarTitle)
        .font(.system(size: 22, weight: .bold))
        .foregroundStyle(isDark ? Color.white : Color.black)
      Spacer()
    }
  }

  private func sidebarRow(item: ContextSidebarItem, flatIndex: Int) -> some View {
    let focused = model.contextSidebarIndex == flatIndex
    let fgColor: Color = focused
      ? (isDark ? .black : .white)
      : (isDark ? .white.opacity(item.isActive ? 1.0 : 0.80) : .black.opacity(item.isActive ? 0.95 : 0.74))
    let subColor: Color = focused
      ? (isDark ? .black.opacity(0.68) : .white.opacity(0.78))
      : (isDark ? .white.opacity(0.55) : .black.opacity(0.50))
    let bgColor: Color = focused
      ? (isDark ? .white : .black)
      : (isDark ? Color.white.opacity(item.isActive ? 0.13 : 0.04) : Color.black.opacity(item.isActive ? 0.09 : 0.03))
    let checkColor: Color = focused ? (isDark ? .black : .white) : (isDark ? .cyan : .accentColor)
    return Button {
      model.contextSidebarIndex = flatIndex
      item.action()
    } label: {
      HStack(spacing: 12) {
        Image(systemName: item.symbol)
          .font(.system(size: 16, weight: .semibold))
          .frame(width: 22, alignment: .center)
          .foregroundStyle(fgColor)
        VStack(alignment: .leading, spacing: 2) {
          Text(item.title)
            .font(.system(size: 16, weight: focused || item.isActive ? .semibold : .medium))
            .foregroundStyle(fgColor)
            .lineLimit(1)
          if let subtitle = item.subtitle, !subtitle.isEmpty {
            Text(subtitle)
              .font(.system(size: 12, weight: .regular))
              .foregroundStyle(subColor)
              .lineLimit(1)
          }
        }
        Spacer(minLength: 6)
        if let badge = item.badge {
          Text(badge)
            .font(.system(size: 13, weight: .bold))
            .foregroundStyle(fgColor)
        }
        if item.isActive {
          Image(systemName: "checkmark")
            .font(.system(size: 13, weight: .bold))
            .foregroundStyle(checkColor)
        }
      }
      .padding(.horizontal, 14)
      .padding(.vertical, 9)
      .background(bgColor, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
    }
    .buttonStyle(.plain)
    .focusable(false)
    .onHover { hovering in
      if hovering { model.contextSidebarIndex = flatIndex }
    }
    .id(flatIndex)
  }

  private var sectionsList: some View {
    let sections = model.contextSidebarSections
    var runningOffsets: [Int] = []
    var cursor = 0
    for sec in sections {
      runningOffsets.append(cursor)
      cursor += sec.items.count
    }
    return ScrollViewReader { proxy in
      ScrollView(.vertical, showsIndicators: false) {
        VStack(alignment: .leading, spacing: 14) {
          ForEach(Array(sections.enumerated()), id: \.element.id) { secIdx, sec in
            sectionBlock(section: sec, baseOffset: runningOffsets[secIdx])
          }
        }
        .padding(.vertical, 2)
      }
      .onAppear {
        proxy.scrollTo(model.contextSidebarIndex, anchor: .center)
      }
      .onChange(of: model.contextSidebarIndex) { _, idx in
        withAnimation(.easeInOut(duration: 0.14)) {
          proxy.scrollTo(idx, anchor: .center)
        }
      }
    }
  }

  private func sectionBlock(section: ContextSidebarSection, baseOffset: Int) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(section.title)
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(isDark ? Color.white.opacity(0.48) : Color.black.opacity(0.46))
        .padding(.horizontal, 6)
      ForEach(Array(section.items.enumerated()), id: \.element.id) { localIdx, item in
        sidebarRow(item: item, flatIndex: baseOffset + localIdx)
      }
    }
  }



  var body: some View {
    let cardTint: Color = isDark ? Color.black.opacity(0.78) : Color.white.opacity(0.84)
    let borderTint: Color = isDark ? Color.white.opacity(0.16) : Color.black.opacity(0.10)
    return ZStack(alignment: .leading) {
      scrim
      VStack(alignment: .leading, spacing: 16) {
        header
        sectionsList
      }
      .padding(22)
      .frame(width: 320)
      .frame(maxHeight: .infinity)
      .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
      .background(cardTint, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: 24, style: .continuous)
          .strokeBorder(borderTint, lineWidth: 1)
      )
      .shadow(color: .black.opacity(isDark ? 0.45 : 0.16), radius: 28, y: 12)
      .padding(.vertical, 24)
      .padding(.leading, 24)
    }
    .transition(.move(edge: .leading).combined(with: .opacity))
  }
}
