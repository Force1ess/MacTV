import AVFoundation
import AppKit
import Combine
import CoreImage
import MTVCore
import SwiftUI

private extension String {
  var nonEmptySourceTitle: String { isEmpty ? "影片文件夹" : self }
}

enum Section: String, CaseIterable {
  case home = "首页"
  case library = "影片"
  case bilibili = "哔哩哔哩"
  case extensions = "应用"
  case settings = "设置"
}
enum InputAction {
  case up, down, left, right, select, back, menu, home
  case text(String)
  case delete
}

enum TextEntryTarget: Hashable {
  case search, overviewSearch, smbAddress, smbUsername, smbPassword, metadataQuery, metadataToken, localPath, pluginPath, pluginSourceURL, pluginSourceReference, moduleReference, wifiPassword, moonlightHost, iptvSourceURL, assistantPrompt, assistantAPIKey, assistantModel, assistantBaseURL
}

struct LibraryScanObservation: Codable {
  let id: UUID
  let root: String
  let startedAt: Double
  var phase = "running"
  var completedAt: Double?
  var entries: Int?
  var unavailable: Int?
  var limited: Bool?
  var failureDomain: String?
  var failureCode: Int?
}

@MainActor final class AppModel: ObservableObject {
  var mediaFocusLayout: MediaFocusLayout?
  let login = LoginController()
  let dictationKey = RemoteDictationKey()
  let externalApp = ExternalAppSession()
  let nativeMedia = NativeMediaController()
  private var nativeMediaSubscription: AnyCancellable?
  private var externalAppSubscription: AnyCancellable?
  let pinyin = PinyinEngine()
  let videoPresentation = VideoPresentationController()
  let playbackTracks = PlaybackTracksController()
  private var playbackTracksSubscription: AnyCancellable?
  private var videoPresentationSubscription: AnyCancellable?
  let smb = SMBController()
  let metadata = MetadataController()
  let automaticMetadata = AutomaticMetadataController()
  let libraryMaintenance = LibraryMaintenance()
  let localFolders = LocalFolderController()
  let sourceSetup = SourceSetupController()
  let savedSources = SavedSourcesController()
  let pluginManager = PluginManagerController()
  let pluginFolders = LocalFolderController()
  let romFolders = LocalFolderController()
  private var pluginManagerSubscription: AnyCancellable?
  private var pluginFolderSubscription: AnyCancellable?
  private var romFolderSubscription: AnyCancellable?
  @Published private(set) var installedApps: [InstalledMacApp] = []
  @Published private(set) var retroArchSnapshot = RetroArchLibrarySnapshot(appURL: nil, cores: [], games: [])
  @Published var retroArchSelectedSystem: String = ""
  var installedAppRows: [[InstalledMacApp]] {
    stride(from: 0, to: installedApps.count, by: 6).map {
      Array(installedApps[$0..<min($0 + 6, installedApps.count)])
    }
  }
  private var pluginCatalogGeneration = UUID()
  let libraryOverview = LibraryOverviewController()
  let libraryBrowser = LibraryBrowseController()
  private var libraryBrowseSubscription: AnyCancellable?
  @Published private(set) var libraryBrowseOptions = LibraryBrowseOptions()
  var rootBrowseCache: (options: LibraryBrowseOptions, query: String, items: [MediaItem])?
  private var overviewSubscription: AnyCancellable?
  private var pendingOverviewItem: (selection: LibrarySourceSelection, id: String, generation: UUID, returnTo: SavedContentReturn?)?
  lazy var continueWatching = ContinueWatchingController(store: resumeStore)
  lazy var watchlist = WatchlistController(store: resumeStore)
  private var watchlistSubscription: AnyCancellable?
  let itemActions = ItemActionController()
  private var itemActionsSubscription: AnyCancellable?
  @Published var toastMessage: String?
  private var toastTask: Task<Void, Never>?
  private var historySubscription: AnyCancellable?
  var savedContentReturn: SavedContentReturn?
  var historyReturnEntryID: String? { savedContentReturn?.shelf == .history ? savedContentReturn?.id : nil }
  private var historyOpenID = UUID()
  private var returnToOverview = false
  private var overviewOpenID = UUID()
  private var savedSourcesSubscription: AnyCancellable?
  var sourceStore: LibrarySourceStore
  @Published private(set) var sourceNeedsSetup = false
  @Published private(set) var sourceError: String?
  private var sourceSetupSubscription: AnyCancellable?
  private var sourceSaveTask: Task<Void, Never>?
  private var sourceSaveID = UUID()
  private var sourceSwitchID = UUID()
  private var savingSource = false
  private var localFolderSubscription: AnyCancellable?
  var smokeKeyRoute: [String: String] = [:]
  private var automaticMetadataSubscription: AnyCancellable?
  var metadataStore = MetadataStore()
  @Published private(set) var metadataCacheError: String?
  private var metadataRecords: [String: MetadataMatch] = [:]
  private var localizedSeries: [Int: MetadataCandidate] = [:]
  private var localizedSeriesLoaded = false
  private var seriesLocalizationAttempts: [Int: Date] = [:]
  private var seriesLocalizationTask: Task<Void, Never>?
  private var rawLibrary: [MediaItem] = []
  var libraryFilesForMaintenance: [MediaItem] { rawLibrary }
  private var scanIncremental: LibraryIncrementalState?
  private var scanIncrementalContext: String?
  @Published private(set) var libraryReusedCount = 0
  @Published private(set) var libraryNFOReadCount = 0
  @Published private(set) var libraryMetadataFailureCount = 0
  var libraryIndex: LibraryIndexStore
  var smbLibraryIndex: SMBLibraryIndexStore
  let resumeStore: PlaybackResumeStore
  @Published private(set) var libraryStatus = ""
  @Published private(set) var libraryIndexedAt: Date?
  @Published private(set) var libraryIndexError: String?
  @Published private(set) var libraryRefreshing = false
  @Published private(set) var libraryNeedsAttention = false
  private var libraryScanWorker: Task<LibraryScanResult, Error>?
  private var libraryCommitTask: Task<Void, Never>?
  private var libraryScanTimeout: Task<Void, Never>?
  private var metadataSubscription: AnyCancellable?
  private var loginSubscription: AnyCancellable?
  private var pinyinSubscription: AnyCancellable?
  private var smbSubscription: AnyCancellable?
  private var activeSMBShares: [MountedSMBShare] = []
  private var currentSMBBoundary: URL?
  private var currentSMBProfile: SMBProfile?
  private var currentSMBAddress = ""
  private var smbMountInvalid = false
  private struct PendingSMBPlayback { let id: String; let fromBeginning: Bool }
  private var pendingSMBPlayback: PendingSMBPlayback?
  private let networkPath = NetworkPathObserver()
  private var networkRecovery = SMBNetworkRecovery()
  var needsSMBReconnect: Bool { (currentSMBProfile != nil || !currentSMBAddress.isEmpty) && (currentSMBBoundary == nil || smbMountInvalid) }
  var hasLibrarySource: Bool { !mediaRoot.isEmpty || currentSMBProfile != nil }
  var smbReconnectColumn: Int { libraryPath.isEmpty ? 1 : 3 }
  var savedSourcesColumn: Int { needsSMBReconnect ? 2 : 1 }
  var libraryBrowseColumn: Int { savedSourcesColumn + 1 }
  var mediaSourceDisplay: String {
    if let profile = currentSMBProfile { return profile.address }
    return currentSMBBoundary == nil ? (mediaRoot.isEmpty ? "尚未选择影片目录" : mediaRoot) : currentSMBAddress
  }
  struct LibrarySourceSnapshot {
    let incremental: LibraryIncrementalState?
    let incrementalContext: String?
    let path: String
    let files: [MediaItem]
    let boundary: URL?
    let smbProfile: SMBProfile?
    let smbAddress: String
    let status: String
    let indexedAt: Date?
    let warning: Bool
    let indexError: String?
    let mountInvalid: Bool
  }
  func captureLibrarySource() -> LibrarySourceSnapshot {
    LibrarySourceSnapshot(incremental: scanIncremental, incrementalContext: scanIncrementalContext,
      path: mediaRoot, files: rawLibrary, boundary: currentSMBBoundary,
      smbProfile: currentSMBProfile, smbAddress: currentSMBAddress,
      status: libraryStatus, indexedAt: libraryIndexedAt, warning: libraryNeedsAttention,
      indexError: libraryIndexError, mountInvalid: smbMountInvalid)
  }
  func restoreLibrarySource(_ snapshot: LibrarySourceSnapshot) {
    scanIncremental = snapshot.incremental; scanIncrementalContext = snapshot.incrementalContext
    sourceSwitchID = UUID(); pendingOverviewItem = nil; libraryOverview.close()
    libraryCommitTask?.cancel()
    pendingSMBPlayback = nil
    libraryScanID = UUID()
    libraryScanWorker?.cancel()
    libraryScanTimeout?.cancel()
    loading = false
    libraryRefreshing = false
    mediaRoot = snapshot.path
    currentSMBBoundary = snapshot.boundary
    currentSMBProfile = snapshot.smbProfile
    currentSMBAddress = snapshot.smbAddress
    smbMountInvalid = snapshot.mountInvalid
    libraryStatus = snapshot.status
    libraryIndexedAt = snapshot.indexedAt
    libraryNeedsAttention = snapshot.warning
    libraryIndexError = snapshot.indexError
    applyLibraryItems(snapshot.files)
  }
  func releaseInactiveSMBShares() async {
    guard !playbackPresented, !loading else { return }
    let old = activeSMBShares.filter { $0.mount != currentSMBBoundary }
    let reports = await SMBMountClient.retire(old, deadline: 1)
    let removed = Set(reports.filter { $0.outcome == "removed" }.map(\.mountID))
    activeSMBShares.removeAll { removed.contains($0.mount.lastPathComponent) }
    ArtworkRefresh.shared.setSMBShares(activeSMBShares)
  }
  private func currentValidatedSMBShare(_ boundary: URL?) throws -> MountedSMBShare? {
    guard let boundary else { return nil }
    guard let share = activeSMBShares.first(where: { $0.mount.standardizedFileURL.path == boundary.standardizedFileURL.path }) else { throw SMBFailure.mountChanged(3) }
    try share.validateCurrentMount()
    return share
  }
  private func markSMBMountUnavailable(_ error: Error) {
    guard currentSMBBoundary != nil else { return }
    smbMountInvalid = true; libraryNeedsAttention = true; networkRecovery.failed()
    pendingSMBPlayback = nil
    if playbackSourceID == "local" { stopPlayback() }
    libraryStatus = L("共享连接已失效，已保留索引；请重新连接。")
    ArtworkRefresh.shared.setSMBShares(activeSMBShares)
    let profile = currentSMBProfile, attempt = sourceSwitchID
    if let profile {
      let store = smbLibraryIndex
      Task {
        guard let snapshot = try? await store.load(profile: profile), sourceSwitchID == attempt,
          currentSMBProfile == profile, smbMountInvalid else { return }
        applyLibraryItems(snapshot.offlineItems(), preservingPosition: true); libraryIndexedAt = snapshot.scannedAt
      }
    }
  }
  @Published var section: Section = .home
  let information = AboutMacTV()
  private var informationSubscription: AnyCancellable?
  let phoneCompanion = PhoneCompanionService()
  let bluetooth = BluetoothController()
  let wifi = WiFiController()
  let detailShelf = DetailCollectionShelf()
  let deepSeekHarness = DeepSeekHarnessController()
  private var deepSeekHarnessSubscription: AnyCancellable?
  private var bluetoothSubscription: AnyCancellable?
  private var wifiSubscription: AnyCancellable?
  private var detailShelfSubscription: AnyCancellable?
  private var pendingWiFiSSID: String?
  private var lastRemoteStreamRecoveryAt: Double = 0
  private var lastRemoteStreamRecoveryID: String?
  @Published var setupGuideVisible = false
  @Published var mediaSessionConsent: MediaSessionConsent?
  @Published var mediaSessionConsentSelection = 1
  var testMediaSessionApprovals = Set<String>()
  var revokedMediaSessionScopes = Set<String>()
  @Published var guideInputDevices: InputDeviceInventory?
  @Published var appearance = TVAppearance(rawValue: UserDefaults.standard.string(forKey: "mtv.appearance") ?? "dark") ?? .dark
  @Published var loudnessEqualization = !CommandLine.arguments.contains("--ui-smoke")
    && UserDefaults.standard.bool(forKey: "mtv.audio.loudnessEqualization")
  @Published var glassEnabled = UserDefaults.standard.object(forKey: "mtv.glass") as? Bool ?? true
  @Published var appearanceVisible = false
  @Published var appearanceSelection = 0
  @Published var settingsSidebarFocus = true
  @Published var navigationTabs = TVNavigationTab.load()
  @Published var navigationCustomizationVisible = false
  @Published var navigationCustomizationIndex = 0
  @Published var settingsGroup = 1
  var sourceEditorReturnsToSavedSources = false
  @Published var setupGuideStep = 0
  @Published var setupGuideSelection = 0
  @Published var lastDictationRequest = "idle"
  @Published var accountSettingsVisible = false
  @Published var accountSettingsIndex = 0
  private var playbackFilesByFolder: [URL: [MediaItem]] = [:]
  @Published var library: [MediaItem] = [] {
    didSet {
      let files = library.compactMap { item -> (URL, MediaItem)? in
        guard item.source == "local", item.localMetadata?.sourceReachable != false,
          let file = item.url.flatMap(URL.init(string:)), file.isFileURL else { return nil }
        return (file.deletingLastPathComponent().standardizedFileURL, item)
      }
      playbackFilesByFolder = Dictionary(grouping: files, by: { $0.0 }).mapValues {
        $0.map { $0.1 }.sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
      }
    }
  }
  @Published var libraryCatalog = LibraryCatalog()
  @Published var libraryPath: [MediaItem] = []
  private struct LibraryPosition {
    let section: Section
    let query: String
    let row: Int
    let column: Int
  }
  private var libraryHistory: [LibraryPosition] = []
  @Published var online: [MediaItem] = []
  @Published var plugins: [PluginRecord] = []
  @Published var pluginIssues: [String] = []
  @Published var activePlugin: PluginRecord?
  @Published var bilibiliChannel: BilibiliChannel = .home
  @Published var contextSidebarVisible = false
  @Published var contextSidebarIndex = 0
  var contextSidebarReturnFocus: (row: Int, column: Int)?
  @Published var quarkSortField: QuarkSortField = QuarkSortField.load().field
  @Published var quarkSortAscending: Bool = QuarkSortField.load().ascending
  @Published var moonlightHosts: [MoonlightHostConfig] = MoonlightService.loadHosts()
  @Published var moonlightSelectedHost: String = MoonlightService.loadHosts().first?.host ?? ""
  @Published var moonlightQuality: MoonlightQualityPreset = MoonlightService.loadQualityPreset()
  @Published var iptvSources: [IPTVSourceConfig] = IPTVService.allSources()
  @Published var iptvSelectedSourceID: String = IPTVService.selectedSourceID()
  var iptvLoadedSourceID: String = ""
  @Published var iptvChannels: [IPTVChannel] = []
  @Published var iptvSelectedGroup: String = ""
  @Published var iptvRecentTitles: [String] = IPTVService.loadRecentChannelTitles()
  @Published var youtubeFeed: YouTubeChannelFeed = .home
  @Published var neteaseChart: NetEaseChart = .hot
  @Published var neteasePersonalFeed: String = ""
  @Published var neteaseFreeOnly: Bool = false
  var neteaseTracksCache: [NetEaseTrack] = []
  private var bilibiliLastSearch = ""
  var hasBilibiliTabs: Bool { section == .bilibili && activePlugin?.id == "mtv.bilibili" }
  var isRetroArchModule: Bool { section == .bilibili && activePlugin?.id == "mtv.retroarch" }
  var isPhotosModule: Bool { section == .bilibili && activePlugin?.manifest.nativeLibraries?.contains("photos") == true }
  var isMusicModule: Bool { section == .bilibili && activePlugin?.manifest.nativeLibraries?.contains("music") == true }
  var moduleIsStreamlined: Bool {
    section == .bilibili && (activePlugin?.id == "mtv.bilibili" || activePlugin?.id == "mtv.quark" || isPhotosModule || isMusicModule)
  }
  var moduleHasToolbarRow: Bool { section != .bilibili || !moduleIsStreamlined }
  var retroArchSystems: [String] { [""] + retroArchSnapshot.systems }
  var hasRetroArchSystemTabs: Bool { isRetroArchModule && !retroArchSnapshot.systems.isEmpty }
  var hasModuleSubnavigation: Bool { hasBilibiliTabs || (section == .bilibili && (activePlugin?.id == "mtv.quark" || activePlugin?.id == "mtv.retroarch")) }
  var moduleToolbarRow: Int { 1 }
  var bilibiliChannelRow: Int { moduleHasToolbarRow ? 2 : 1 }
  @Published var moduleNextPage: String?
  @Published var moduleNeedsLogin = false
  private var autoPromptedLoginKey: String?
  @Published var modulePath: [MediaItem] = []
  struct ModuleLoadFailure {
    let pluginID: String
    let action: String
    let input: [String: String]
    let append: Bool
    let path: [String]
    let query: String
    let message: String
  }
  @Published var moduleLoadFailure: ModuleLoadFailure?
  var moduleHasFooter: Bool { moduleNextPage != nil || moduleLoadFailure != nil || (moduleNeedsLogin && online.isEmpty && activePlugin?.manifest.authentication != nil) }
  struct ModuleSnapshot {
    let items: [MediaItem]
    let next: String?
    let query: String
    let failure: ModuleLoadFailure?
    let row: Int
    let column: Int
    let savedDetail: MediaItem?
    let savedReturn: SavedContentReturn?
  }
  var moduleHistory: [ModuleSnapshot] = []
  var moduleSessionAccess: PluginClient.SessionAccess = .stored
  @Published var focus = FocusGrid(rows: [5, 1, 4])
  @Published var detail: MediaItem? {
    didSet {
      if let item = detail {
        if oldValue?.id != item.id || oldValue?.reference != item.reference {
          syncOrConfigureDetailShelf(for: item)
        }
      } else {
        detailShelf.reset()
      }
    }
  }
  @Published var detailAction = 0
  @Published var notice: String?
  @Published private var foregroundLoading = false
  var loading: Bool {
    get { foregroundLoading || libraryRefreshing }
    set { foregroundLoading = newValue }
  }
  @Published var search = ""
  weak var systemTextView: MTVSystemTextView?
  @Published var keyboardSession = UUID()
  enum InputBarFocus: Equatable { case none, textField, microphone, phonePairing }
  @Published var keyboardVisible = false {
    didSet {
      if keyboardVisible && !oldValue {
        keyboardSession = UUID()
        keyboardUsesOnScreenPad = true
        phoneInputActionIndex = 0
        phonePairingTabVisible = false
        systemDictationActive = false
        inputBarFocus = .none
        inputCursorOffset = inputText.count
      } else if !keyboardVisible && oldValue {
        phonePairingTabVisible = false
        systemDictationActive = false
      }
    }
  }
  @Published var keyboardUsesOnScreenPad = true
  @Published var phoneInputActionIndex = 0
  @Published var phonePairingTabVisible = false
  @Published var systemDictationActive = false
  var dictationStartedAt: Date = .distantPast
  @Published var inputBarFocus: InputBarFocus = .none
  @Published var inputCursorOffset: Int = 0
  @Published var textEntryTarget: TextEntryTarget = .search {
    didSet { keyboardSession = UUID() }
  }
  @Published var keyboardDraft = ""
  @Published var keyboardSymbols = false
  private var savedKeyboardMode: (Bool, Bool)?
  private var moduleLookupOwner: String?
  var inputText: String {
    get { textEntryTarget == .search ? search : keyboardDraft }
    set { if textEntryTarget == .search { search = newValue } else { keyboardDraft = newValue } }
  }
  var keyboardSecret: Bool { textEntryTarget == .smbPassword || textEntryTarget == .metadataToken || textEntryTarget == .wifiPassword || textEntryTarget == .assistantAPIKey }
  var keyboardNeedsPunctuationRow: Bool {
    switch textEntryTarget {
    case .smbAddress, .smbUsername, .smbPassword, .metadataToken, .localPath, .pluginPath, .pluginSourceURL, .pluginSourceReference, .moduleReference, .wifiPassword, .moonlightHost, .iptvSourceURL, .assistantAPIKey, .assistantModel, .assistantBaseURL:
      return true
    case .search, .overviewSearch, .metadataQuery, .assistantPrompt:
      return false
    }
  }
  var keyboardRows: [[String]] {
    let baseContent: [[String]]
    if keyboardSymbols {
      baseContent = KeyboardLayout.symbols
    } else if keyboardNeedsPunctuationRow {
      baseContent = [
        KeyboardLayout.rows[3], // 1234567890
        KeyboardLayout.rows[0], // QWERTYUIOP
        KeyboardLayout.rows[1], // ASDFGHJKL
        KeyboardLayout.rows[2], // ZXCVBNM
        KeyboardLayout.rows[4], // punctuation
      ]
    } else {
      baseContent = [
        KeyboardLayout.rows[3], // 1234567890
        KeyboardLayout.rows[0], // QWERTYUIOP
        KeyboardLayout.rows[1], // ASDFGHJKL
        KeyboardLayout.rows[2], // ZXCVBNM
      ]
    }
    let isSmoke = CommandLine.arguments.contains("--ui-smoke")
    let bottom: [String]
    if keyboardSecret {
      bottom = ["大小写", "符号", "空格", "退格", "清空", "完成"]
    } else if isSmoke {
      bottom = ["中/英", "大小写", "符号", "空格", "退格", "清空", "听写", "完成"]
    } else {
      bottom = ["中/英", "大小写", "符号", "空格", "退格", "清空", "完成"]
    }
    return baseContent + [bottom]
  }
  var keyboardDisplayText: String {
    keyboardSecret ? String(repeating: "•", count: inputText.count) : inputText
  }
  var keyboardTitle: String {
    switch textEntryTarget {
    case .search: return L("搜索")
    case .overviewSearch: return L("搜索全部资料库")
    case .smbAddress: return L("服务器地址")
    case .smbUsername: return L("Username")
    case .smbPassword: return L("密码")
    case .metadataQuery: return L("查找影片信息")
    case .metadataToken: return L("TMDB 访问令牌")
    case .localPath: return L("影片目录路径")
    case .pluginPath: return L("插件文件夹路径")
    case .pluginSourceURL: return L("Git Repository URL")
    case .pluginSourceReference: return L("Git Branch or Tag")
    case .moduleReference: return L("打开视频编号或链接")
    case .wifiPassword: return pendingWiFiSSID.map { L("Wi-Fi 密码 · \($0)") } ?? L("Wi-Fi 密码")
    case .moonlightHost: return L("Moonlight 串流主机 IP")
    case .iptvSourceURL: return L("IPTV M3U 直播源地址")
    case .assistantPrompt: return L("DeepSeek Harness 指令")
    case .assistantAPIKey: return L("DeepSeek API Key")
    case .assistantModel: return L("模型名称")
    case .assistantBaseURL: return L("接口地址（留空使用默认）")
    }
  }
  @Published var keyboardFocus = FocusGrid(rows: KeyboardLayout.rows.map(\.count))
  @Published var composing = ""
  @Published var chinese = (Bundle.main.preferredLocalizations.first ?? "en").hasPrefix("zh")
  @Published var uppercase = false
  @Published var candidateIndex = 0
  @Published var candidateFocus = false
  @Published var player: AVPlayer?
  @Published var vlcEngine: VLCPlaybackEngine?
  @Published var mpvEngine: MPVPlaybackEngine?
  @Published var preferredEngine: PlaybackEngineChoice
  @Published var enginePickerVisible = false
  @Published var audioOutputVisible = false
  @Published var audioOutputIndex = 0
  @Published var audioOutputDevices: [AudioOutputDevice] = []
  @Published var enginePickerIndex = 0
  @Published var preparingPlayback = false
  var playbackBenchmark: PlaybackBenchmarkRecord?
  var playbackBenchmarkStarted = 0.0
  var benchmarkTimeObserver: NSKeyValueObservation?
  @Published private(set) var playbackSelectionReason = ""
  private var preflightTask: Task<Void, Never>?
  private var preparationWatchdog: Task<Void, Never>?
  private var remoteMedia: PreparedRemoteMedia?
  private(set) var originalRemoteMedia: OriginalRemoteMedia?
  private var pendingRemoteResources: [RemoteHeaderStream] = []
  private var smokePreparationTrace: Task<Void, Never>?
  private var smokeTimeoutGeneration: UUID?
  var smokePlaybackResolution: [String: Any] = [:]
  var smokePlaybackFailureDetails: [[String: Any]] = []
  private var preflightGeneration = UUID()
  @Published var playbackTitle = ""
  @Published var playbackState = ""
  @Published private(set) var playbackInterruption: String?
  @Published var playbackInterruptionButton = 0
  private var playbackInterruptionIsFailure = false
  var playbackInterruptionTitle: String { playbackInterruptionIsFailure ? "暂时无法播放" : "正在等待媒体" }
  var playbackRetryItem: MediaItem?
  @Published var documentationPlayerBackdrop: String? = nil
  @Published var documentationHeroItem: MediaItem? = nil
  func presentDocumentationModule(_ plugin: PluginRecord, items: [MediaItem], channel: BilibiliChannel = .home, navColumn: Int) {
    section = .bilibili
    activePlugin = plugin
    bilibiliChannel = channel
    modulePath = []
    search = ""
    moduleLoadFailure = nil
    moduleNeedsLogin = false
    online = items
    rebuildFocus()
    focus.select(row: 0, column: navColumn)
  }
  private var playbackRetryFromBeginning = false
  private var protectsUnverifiedResume = false
  private var systemResumeAttempted = false
  private var playbackHealthTask: Task<Void, Never>?
  private var playbackProgress = PlaybackProgressMonitor()
  @Published var elapsed = 0.0
  @Published var duration = 0.0
  @Published var paused = false
  @Published var playerButton = 1
  @Published var playbackQualityVisible = false
  @Published var playbackEpisodesVisible = false
  private var standbyLivePlayer: AVPlayer?
  private var standbyLiveChannelID: String?
  private var standbyLiveWarmTask: Task<Void, Never>?
  @Published var qualitySelection = 0
  @Published var bilibiliQualityOptions: [PlaybackQualityOption] = []
  @Published var bilibiliActualQuality: Int?
  @Published var bilibiliActualQualityTitle = ""
  @Published var bilibiliQualityNote = ""
  var bilibiliQualityPreference = CommandLine.arguments.contains("--ui-smoke") ? "auto" : (UserDefaults.standard.string(forKey: "mtv.bilibili.quality") ?? "auto")
  var quarkQualityPreference = CommandLine.arguments.contains("--ui-smoke") ? "auto" : (UserDefaults.standard.string(forKey: "mtv.quark.quality") ?? "auto")
  var youtubeQualityPreference = CommandLine.arguments.contains("--ui-smoke") ? "auto" : (UserDefaults.standard.string(forKey: "mtv.youtube.quality") ?? "auto")
  @Published var systemHasMarkedText = false
  private var appFolderWatchers: [DispatchSourceFileSystemObject] = []
  private var appFolderRefreshTask: Task<Void, Never>?
  private var appsDidBecomeActiveObserver: NSObjectProtocol?
  var pendingQualityResume: PlaybackQualityResume?
  @Published var playerControlsVisible = true {
    didSet { TVPointerFocus.setPlaybackCursorHidden(playbackPresented && !playerControlsVisible) }
  }
  @Published var playerTimelineFocused = false
  @Published var playerScrub: PlayerScrubDraft?
  @Published var playerSeekPreview: Double?
  var playerSeekTicket: UUID?
  var playerSeekPreviewTask: Task<Void, Never>?
  var timelineFrameForTesting: CGRect?
  @Published var mediaRoot: String
  private var observer: NSKeyValueObservation?
  private var playbackEndFailureObserver: NSObjectProtocol?
  private var playbackCompletionObserver: NSObjectProtocol?
  @Published private(set) var playbackCompleted = false
  @Published private(set) var nextEpisodePlan: EpisodeContinuationPlan?
  @Published private(set) var episodeChoices: EpisodeContinuationPlan?
  @Published var episodeChoiceIndex = 0
  private var modulePlaybackContinuation: ModulePlaybackContinuation?
  @Published private(set) var checkingModuleContinuation = false
  private var moduleContinuationGeneration = UUID()
  private var moduleContinuationTask: Task<Void, Never>?
  var playbackResolveTask: Task<Void, Never>?
  var checkingContinuationLabel: String { modulePlaybackContinuation?.value.label ?? "后续内容" }
  func moduleContinuationDiagnosticsForTesting() -> [String: String] {
    guard CommandLine.arguments.contains("--ui-smoke"), let value = modulePlaybackContinuation else { return [:] }
    return ["currentReference": value.value.currentReference, "collectionReference": value.value.collectionReference,
      "sessionAccess": value.sessionAccess == .guest ? "guest" : "stored", "currentID": value.currentID]
  }
  var hasInPlayerEpisodes: Bool { detailShelf.hasShelfItems }
  var isLiveBroadcastPlayback: Bool { playbackSourceID == "mtv.iptv" }
  var playerControlIndices: [Int] {
    if isLiveBroadcastPlayback {
      return [10, 1, 7, 3] + (hasInPlayerEpisodes ? [12] : [])
    }
    return [10, 0, 1, 2, 7, 3, 4, 8] + (hasInPlayerEpisodes ? [12] : []) + (hasBilibiliQualityMenu ? [11] : [])
  }
  @Published private(set) var loadingNextVideo = false
  func adjacentVideo(_ direction: Int) -> MediaItem? {
    guard let current = playingItem else { return nil }
    let shelfEps = detailShelf.currentEpisodes
    if shelfEps.count > 1,
      let shelfIdx = shelfEps.firstIndex(where: {
        $0.id == current.id || ($0.reference != nil && $0.reference == current.reference)
      }),
      shelfEps.indices.contains(shelfIdx + direction) {
      return shelfEps[shelfIdx + direction]
    }
    if direction == 1, let nextPart = modulePlaybackContinuation?.value.next {
      return nextPart
    }
    let videos: [MediaItem]
    if current.source == "local" {
      guard let url = current.url.flatMap(URL.init(string:)), url.isFileURL else { return nil }
      let folder = url.deletingLastPathComponent().standardizedFileURL
      videos = playbackFilesByFolder[folder] ?? []
    } else {
      guard activePlugin?.id == current.source else { return nil }
      videos = online.filter { item in
        item.source == current.source && (item.kind == nil || item.kind == .video)
      }
    }
    guard let index = videos.firstIndex(where: { $0.id == current.id }),
      videos.indices.contains(index + direction) else { return nil }
    return videos[index + direction]
  }
  private var canLoadNextVideoPage: Bool {
    guard let item = playingItem, item.source != "local", activePlugin?.id == item.source else { return false }
    return online.contains { $0.id == item.id } && moduleNextPage != nil && moduleLoadFailure == nil
  }
  var hasNextVideo: Bool { adjacentVideo(1) != nil || canLoadNextVideoPage }
  func canStepVideo(_ direction: Int) -> Bool {
    !loadingNextVideo && (direction > 0 ? hasNextVideo : adjacentVideo(-1) != nil)
  }
  func stepVideo(_ direction: Int) {
    guard canStepVideo(direction) else { return }
    if let item = adjacentVideo(direction) { openAdjacentVideo(item); return }
    let request = playbackRequestID
    loadingNextVideo = true
    Task {
      defer {
        loadingNextVideo = false
        if playbackRequestID == request, playbackCompleted { returnAfterPlayback() }
      }
      for _ in 0..<20 {
        guard playbackPresented, playbackRequestID == request, canLoadNextVideoPage else { return }
        loadMoreModuleIfNeeded()
        await loadTask?.value
        guard playbackPresented, playbackRequestID == request else { return }
        if let item = adjacentVideo(1) { openAdjacentVideo(item); return }
        if let failure = moduleLoadFailure { notice = failure.message; return }
      }
    }
  }
  private func openAdjacentVideo(_ item: MediaItem) {
    detail = nil
    let sessionAccess = modulePlaybackContinuation?.sessionAccess
    play(item, sessionAccessOverride: sessionAccess, switchingVideo: true)
  }
  var playerControlCount: Int { playerControlIndices.count }
  @Published var playbackRate: Float = 1
  @Published var playbackSpeedVisible = false
  @Published var playbackSpeedIndex = 1
  let playbackRates: [Float] = [0.5, 1, 1.25, 1.5, 1.75, 2]
  var playingItem: MediaItem? { playbackRetryItem }
  @Published var playbackVolume: Float = CommandLine.arguments.contains("--ui-smoke")
    ? 1
    : PlaybackVolumeControl.restored(UserDefaults.standard.object(forKey: PlaybackVolumeControl.preferenceKey) as? Float)
  @Published var playbackVolumeVisible = false
  @Published var playbackVolumeSelection = 1
  @Published var playerVolumeHUDVisible = false
  @Published var playerSeekHUD: String? = nil
  private var seekStreakCount = 0
  private var seekLastDirection = 0
  private var seekLastAt: Date = .distantPast
  func resetSeekAcceleration() {
    seekStreakCount = 0
    seekLastDirection = 0
    seekLastAt = .distantPast
  }
  func acceleratedSeekDelta(direction: Int) -> Double {
    let dir = direction < 0 ? -1 : 1
    let now = Date()
    if dir == seekLastDirection && now.timeIntervalSince(seekLastAt) < 0.45 {
      seekStreakCount += 1
    } else {
      seekStreakCount = 1
      seekLastDirection = dir
    }
    seekLastAt = now
    let rawStep: Double
    switch seekStreakCount {
    case 1...3: rawStep = 10
    case 4...7: rawStep = 20
    case 8...12: rawStep = 30
    case 13...18: rawStep = 60
    case 19...25: rawStep = 120
    default: rawStep = 180
    }
    let capped: Double
    if duration > 0 {
      capped = max(10, min(rawStep, (duration * 0.06).rounded()))
    } else {
      capped = rawStep
    }
    return Double(dir) * capped
  }
  private var playerVolumeHUDTask: Task<Void, Never>?
  private var playerSeekHUDTask: Task<Void, Never>?
  var lastNonzeroVolume: Float = 1
  let avAudioBoost = AVAudioBoostController()
  private var volumeMonitor: Any?
  private var systemVolumeObserver: SystemVolumeObserver?
  var observedSystemVolume: Float? = nil
  var observedSystemMute = false
  private var timeObserver: Any?
  private var currentMediaID: String?
  private var playbackSourceID: String?
  private var testVideoOutput: AVPlayerItemVideoOutput?
  private var keyMonitor: Any?
  private var pointerMonitor: Any?
  private var returnGestureMonitor: Any?
  var loadTask: Task<Void, Never>?
  private var playbackWatchdog: Task<Void, Never>?
  private var controlsTask: Task<Void, Never>?
  var moduleGeneration = UUID()
  var playbackRequestID = UUID() {
    didSet { if mediaSessionConsent?.requestID != playbackRequestID { mediaSessionConsent = nil } }
  }
  private(set) var libraryScanObservation: LibraryScanObservation?
  private var libraryScanID = UUID() {
    didSet {
      if let observation = libraryScanObservation, observation.id != libraryScanID,
        ["running", "readComplete"].contains(observation.phase) {
        libraryScanObservation?.phase = "cancelled"
        libraryScanObservation?.completedAt = Date().timeIntervalSince1970
      }
    }
  }
  private var lastSavedSecond = 0
  var hasUserSubtitleChoice = false
  var hasUserAudioChoice = false
  var automaticSubtitleTask: Task<Void, Never>?
  var localSubtitleContext: LocalSubtitlePlaybackContext?
  let subtitleFiles = LocalSubtitleReader()
  private var retiringVLC: [VLCPlaybackEngine] = []
  private var retiringMPV: [MPVPlaybackEngine] = []
  private var resumeModuleOnLoginDismiss = false
  var focusFirstModuleItemOnLoad = false
  var playbackPresented: Bool { player != nil || vlcEngine != nil || mpvEngine != nil || documentationPlayerBackdrop != nil }
  var candidates: [String] { pinyin.state.candidates }
  var candidateActions: [String] {
    guard !candidates.isEmpty else { return [] }
    return candidates + (pinyin.state.page > 0 ? ["上一页"] : [])
      + (!pinyin.state.lastPage ? ["下一页"] : [])
  }
  var accountPlugins: [PluginRecord] {
    plugins.filter { $0.manifest.authentication != nil || $0.id == "mtv.youtube" || $0.id == "mtv.netease" }
  }
  var homePlugins: [PluginRecord] {
    plugins.filter { $0.manifest.presentation?.showOnHome == true }
  }
  var moduleTitle: String { activePlugin?.title ?? "应用" }
  var navigationSection: Section {
    section == .bilibili && activePlugin?.id != "mtv.bilibili" ? .extensions : section
  }
  var moduleSupportsSearch: Bool { activePlugin?.manifest.capabilities.contains("search") == true }
  var moduleSupportsLookup: Bool { activePlugin?.manifest.capabilities.contains("lookup") == true }
  var bilibiliToolbarHasPrimary: Bool { !hasBilibiliTabs || !modulePath.isEmpty }
  var moduleLookupColumn: Int {
    if hasBilibiliTabs { return bilibiliToolbarHasPrimary ? 1 : 0 }
    return activePlugin?.manifest.authentication == nil ? 1 : 2
  }
  var moduleAccountColumn: Int {
    if hasBilibiliTabs { return (bilibiliToolbarHasPrimary ? 1 : 0) + (moduleSupportsLookup ? 1 : 0) }
    return 1
  }
  var moduleLocationTitle: String {
    ([moduleTitle] + modulePath.map(\.title)).joined(separator: "  ›  ")
  }
  var modulePrimaryTitle: String {
    if !modulePath.isEmpty { return L("返回") }
    return moduleSupportsSearch ? (search.isEmpty ? L("搜索") : search) : L("刷新")
  }
  func modulePrimaryAction() {
    if !modulePath.isEmpty {
      _ = backModuleFolder()
    } else if moduleSupportsSearch {
      showKeyboard()
    } else {
      loadModule()
    }
  }
  var filtered: [MediaItem] {
    if section == .bilibili { return online }
    if section == .library && libraryPath.isEmpty {
      if let cached = rootBrowseCache, cached.options == libraryBrowseOptions, cached.query == search { return cached.items }
      let candidates = libraryCatalog.root + (search.isEmpty ? [] : library.filter { $0.localMetadata?.episode != nil })
      let watchedDates: [String: Date]
      if libraryBrowseOptions.order == .lastWatched {
        var dates: [String: Date] = [:]
        for item in candidates {
          if let date = lastWatchedAt(for: item) { dates[item.id] = date }
        }
        watchedDates = dates
      } else {
        watchedDates = [:]
      }
      let values = libraryBrowseOptions.apply(candidates, query: search, lastWatched: { watchedDates[$0.id] })
      rootBrowseCache = (libraryBrowseOptions, search, values)
      return values
    }
    var items =
      section == .library
      ? currentLibraryItems
      : libraryCatalog.root.filter { $0.kind != .extras }
    if !search.isEmpty, libraryPath.isEmpty {
      items += library.filter { $0.localMetadata?.episode != nil }
    }
    return search.isEmpty
      ? items
      : items.filter {
        $0.title.localizedCaseInsensitiveContains(search)
          || $0.subtitle.localizedCaseInsensitiveContains(search)
      }
  }
  var visibleItems: [MediaItem] { section == .home ? Array(filtered.prefix(24)) : filtered }
  var currentLibraryItems: [MediaItem] {
    guard let parent = libraryPath.last else { return libraryCatalog.root }
    return libraryCatalog.displayedChildren(of: parent)
  }
  var gridColumns: Int {
    if isPhotosModule && !modulePath.isEmpty && visibleItems.allSatisfy({ !$0.isFolder }) { return 5 }
    return (section == .bilibili && !isRetroArchModule) || (section == .library && !libraryPath.isEmpty) ? 4 : 6
  }
  var mediaRows: [[MediaItem]] {
    let items = visibleItems
    let columns = gridColumns
    func chunk(_ list: [MediaItem]) -> [[MediaItem]] {
      stride(from: 0, to: list.count, by: columns).map {
        Array(list[$0..<min($0 + columns, list.count)])
      }
    }
    if section == .bilibili, !isRetroArchModule {
      let folders = items.filter { $0.isFolder && $0.poster == nil }
      let media = items.filter { !($0.isFolder && $0.poster == nil) }
      if !folders.isEmpty && !media.isEmpty {
        return chunk(folders) + chunk(media)
      }
    }
    return chunk(items)
  }
  func mediaItem(atRow row: Int, column: Int) -> MediaItem? {
    let gridRow = row - mediaFocusOffset
    let rows = mediaRows
    guard gridRow >= 0, gridRow < rows.count, column >= 0, column < rows[gridRow].count else { return nil }
    return rows[gridRow][column]
  }
  @Published var heroIndex: Int = 0
  private var heroCarouselTask: Task<Void, Never>?
  var heroItems: [MediaItem] {
    if let doc = documentationHeroItem { return [doc] }
    let candidates = libraryCatalog.root.filter { $0.kind != .extras }
    guard !candidates.isEmpty else { return [] }
    let withArtwork = candidates.filter { ($0.poster ?? $0.localMetadata?.seriesPoster) != nil }
    let pool = withArtwork.isEmpty ? candidates : withArtwork
    let ordered = pool.sorted { lhs, rhs in
      let ld = lastWatchedAt(for: lhs) ?? lhs.addedAt ?? .distantPast
      let rd = lastWatchedAt(for: rhs) ?? rhs.addedAt ?? .distantPast
      if ld != rd { return ld > rd }
      return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
    }
    return Array(ordered.prefix(8))
  }
  var selectedHero: MediaItem? {
    if section == .home, let item = mediaItem(atRow: focus.row, column: focus.column) {
      return item
    }
    let items = heroItems
    guard !items.isEmpty else { return documentationHeroItem ?? libraryCatalog.root.first }
    return items[heroIndex % items.count]
  }
  func stepHero(_ delta: Int) {
    let count = heroItems.count
    guard count > 1 else { return }
    heroIndex = (heroIndex + delta % count + count) % count
    restartHeroCarouselTimer()
  }
  func selectHero(at index: Int) {
    let count = heroItems.count
    guard count > 0, (0..<count).contains(index) else { return }
    heroIndex = index
    restartHeroCarouselTimer()
  }
  func restartHeroCarouselTimer() {
    heroCarouselTask?.cancel()
    heroCarouselTask = nil
    guard !CommandLine.arguments.contains("--ui-smoke"), !DocumentationPreview.isActive else { return }
    heroCarouselTask = Task { @MainActor [weak self] in
      while !Task.isCancelled {
        do { try await Task.sleep(for: .seconds(8)) } catch { return }
        guard let self else { return }
        let items = self.heroItems
        guard self.section == .home,
          !self.playbackPresented,
          self.detail == nil,
          !self.keyboardVisible,
          !self.bluetooth.isPresented,
          !self.wifi.isPresented,
          self.focus.row < self.mediaFocusOffset,
          items.count > 1
        else { continue }
        self.heroIndex = (self.heroIndex + 1) % items.count
      }
    }
  }

  init() {
    GlobalTVHotkey.shared.register()
    if CommandLine.arguments.contains("--ui-smoke") || CommandLine.arguments.contains("--qa-volatile-history") {
      let args = CommandLine.arguments
      let scope = args.firstIndex(of: "--history-test-scope").flatMap { $0 + 1 < args.count ? UUID(uuidString: args[$0 + 1]) : nil }
      resumeStore = scope.map { .isolated(scope: $0) } ?? .isolated()
    } else { resumeStore = PlaybackResumeStore() }
    let testSession = "\(ProcessInfo.processInfo.processIdentifier)-\(UUID().uuidString.prefix(8))"
    smbLibraryIndex = CommandLine.arguments.contains("--ui-smoke")
      ? SMBLibraryIndexStore(root: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
        "Library/Application Support/MTV/TestResults/smb-index-test-\(testSession)"), artwork: SMBArtworkCache(disk: ArtworkCache.shared.disk))
      : SMBLibraryIndexStore(artwork: SMBArtworkCache(disk: ArtworkCache.shared.disk))
    let sourceFile = CommandLine.arguments.contains("--ui-smoke")
      ? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
        "Library/Application Support/MTV/TestResults/source-test-\(testSession).json")
      : LibrarySourceStore.normalFile
    sourceStore = LibrarySourceStore(file: sourceFile)
    savedSources.store = SavedLibrarySourcesStore(file: sourceFile.deletingPathExtension().appendingPathExtension("saved.json"))
    let indexFile = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
      CommandLine.arguments.contains("--ui-smoke")
        ? "Library/Application Support/MTV/TestResults/index-test-\(testSession).json"
        : "Library/Application Support/MTV/Library/index.json")
    libraryIndex = LibraryIndexStore(file: indexFile)
    launchLog.notice("App model initialized")
    // Engine overrides are diagnostic-only; ordinary playback always follows
    // the format policy, including for users who once selected legacy VLC.
    preferredEngine = CommandLine.arguments.contains("--ui-smoke")
      ? (PlaybackEngineChoice(rawValue: UserDefaults.standard.string(forKey: "playbackEngine") ?? "automatic") ?? .automatic)
      : .automatic
    mediaRoot = ""
    if !CommandLine.arguments.contains("--ui-smoke") {
      libraryBrowseOptions = LibraryBrowseOptions.restored(
        kindRaw: UserDefaults.standard.string(forKey: "mtv.library.kind"),
        orderRaw: UserDefaults.standard.string(forKey: "mtv.library.order"),
        reversed: UserDefaults.standard.bool(forKey: "mtv.library.reversed"))
    }
    if CommandLine.arguments.contains("--ui-smoke"),
      let index = CommandLine.arguments.firstIndex(of: "--smb-offline-test-scope"), index + 1 < CommandLine.arguments.count,
      let id = UUID(uuidString: CommandLine.arguments[index + 1]) {
      let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
        "Library/Application Support/MTV/TestResults/SMBOfflineStartup-" + id.uuidString.lowercased())
      sourceStore = LibrarySourceStore(file: root.appendingPathComponent("source.json"))
      smb.profileStore = SMBProfileStore(file: root.appendingPathComponent("connections.json"))
      smbLibraryIndex = SMBLibraryIndexStore(root: root.appendingPathComponent("indexes"), artwork: SMBArtworkCache(disk: ArtworkCache.shared.disk))
      libraryIndex = LibraryIndexStore(file: root.appendingPathComponent("unused-local-index.json"))
    }
    informationSubscription = information.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    sourceSetupSubscription = sourceSetup.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    savedSourcesSubscription = savedSources.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    pluginManagerSubscription = pluginManager.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    pluginFolderSubscription = pluginFolders.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    pluginFolders.title = "选择插件文件夹"
    pluginFolders.shortcutTitle = "下载"
    pluginFolders.shortcutURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
    pluginFolders.onSelect = { [weak self] directory in self?.pluginManager.prepare(directory) }
    pluginFolders.onAddress = { [weak self] in self?.showPluginPath() }
    pluginFolders.onSystemPicker = { [weak self] in self?.choosePluginUsingSystemPanel() }
    romFolderSubscription = romFolders.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    romFolders.title = "选择 RetroArch ROM 目录"
    romFolders.shortcutTitle = "个人目录"
    romFolders.shortcutURL = FileManager.default.homeDirectoryForCurrentUser
    romFolders.onSelect = { [weak self] directory in self?.addRetroArchROMFolder(directory) }
    romFolders.onAddress = { [weak self] in self?.showLocalPath() }
    romFolders.onSystemPicker = { [weak self] in self?.chooseRetroArchROMFolderUsingSystemPanel() }
    if !CommandLine.arguments.contains("--ui-smoke") { loadInstalledApps() }
    pluginManager.onAdd = { [weak self] in
      guard let self else { return }; self.pluginFolders.present(at: self.pluginFolders.shortcutURL)
    }
    pluginManager.onAddSource = { [weak self] in self?.showPluginSourceInput(reference:false) }
    pluginManager.onSourceReference = { [weak self] in self?.showPluginSourceInput(reference:true) }
    pluginManager.onWillChange = { [weak self] id in self?.quiescePlugin(id) }
    pluginManager.onRegistryWillChange = { [weak self] in
      guard let self else { return }
      for plugin in self.plugins where !plugin.id.hasPrefix("mtv.") { self.quiescePlugin(plugin.id) }
    }
    pluginManager.onChanged = { [weak self] in await self?.reloadPluginCatalog() }
    overviewSubscription = libraryOverview.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    libraryOverview.onOpen = { [weak self] source, itemID in self?.openOverviewSource(source, itemID: itemID) }
    libraryOverview.onNavigationIntent = { [weak self] in self?.overviewOpenID = UUID() }
    libraryBrowseSubscription = libraryBrowser.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    libraryBrowser.onApply = { [weak self] value in self?.applyLibraryBrowse(value) }
    savedSources.onSelect = { [weak self] selection, title in self?.selectSavedSource(selection, title: title) }
    savedSources.onAddLocal = { [weak self] in
      self?.sourceEditorReturnsToSavedSources = true; self?.chooseRoot()
    }
    savedSources.onAddNAS = { [weak self] in
      self?.sourceEditorReturnsToSavedSources = true; self?.smb.present()
    }
    savedSources.onWillRemove = { [weak self] in await self?.waitForSourceSave() }
    savedSources.onRemoved = { [weak self] source, remaining in self?.removedLibrarySource(source, remaining: remaining) }
    sourceSetup.onChoose = { [weak self] choice in
      guard let self else { return }
      switch choice {
      case .local: self.chooseRoot()
      case .nas: self.smb.present()
      case .applications: self.continueWithoutLocalSource(destination: .extensions)
      case .later: self.continueWithoutLocalSource(destination: .home)
      }
    }
    loginSubscription = login.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send()
    }
    pinyinSubscription = pinyin.objectWillChange.sink { [weak self] _ in
      self?.objectWillChange.send()
    }
    videoPresentationSubscription = videoPresentation.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    videoPresentation.onDismiss = { [weak self] in self?.showPlayerControls() }
    playbackTracksSubscription = playbackTracks.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    playbackTracks.onDismiss = { [weak self] in self?.showPlayerControls() }
    smbSubscription = smb.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    smb.onEdit = { [weak self] field in self?.showSMBTextEntry(field) }
    smb.onFailureDetails = { [weak self] message in self?.notice = message }
    smb.onConnectionFailure = { [weak self] automatic in
      self?.networkRecovery.failed()
      if automatic {
        self?.libraryStatus = L("自动重连未完成，请手动检查连接或 macOS 访问提示")
        self?.libraryNeedsAttention = true
      }
    }
    smb.onProfileSaved = { [weak self] profile in
      guard let self, let current = self.currentSMBProfile, current.id == profile.id else { return }
      guard current.sameAccount(as: profile), current.address == profile.address else { self.networkRecovery.deactivate(); return }
      self.currentSMBProfile = profile
      if self.currentSMBBoundary != nil { self.networkRecovery.activate(profile) }
      else { self.networkRecovery.deactivate() }
    }
    metadataSubscription = metadata.objectWillChange.sink { [weak self] _ in
      self?.objectWillChange.send()
    }
    metadata.onEditQuery = { [weak self] in self?.showMetadataQuery() }
    metadata.onEditToken = { [weak self] in self?.showMetadataToken() }
    metadata.onApply = { [weak self] item, candidate in
      try self?.applyMetadata(item: item, candidate: candidate)
    }
    automaticMetadataSubscription = automaticMetadata.objectWillChange.sink { [weak self] _ in
      self?.objectWillChange.send()
    }
    automaticMetadata.onReview = { [weak self] item in self?.presentMetadata(for: item) }
    localFolderSubscription = localFolders.objectWillChange.sink { [weak self] _ in
      self?.objectWillChange.send()
    }
    localFolders.onSelect = { [weak self] url in self?.useLocalRoot(url) }
    localFolders.onAddress = { [weak self] in self?.showLocalPath() }
    localFolders.onSystemPicker = { [weak self] in self?.chooseRootUsingSystemPanel() }
    localFolders.onDismiss = { [weak self] in
      self?.sourceEditorCancelled()
    }
    smb.onDismiss = { [weak self] in
      self?.pendingSMBPlayback = nil
      self?.sourceEditorCancelled()
    }
    automaticMetadata.onMatch = { [weak self] item, candidate in
      guard let self else { return false }
      let existing = try self.metadataStore.load()
      guard
        AutomaticMetadata.targets(files: self.rawLibrary, matches: existing).contains(where: {
          $0.id == item.id
        })
      else { return false }
      let inserted = try self.metadataStore.insertAutomatic(targetID: item.id, candidate: candidate)
      if inserted { self.applyLibraryItems(self.rawLibrary, preservingPosition: true) }
      return inserted
    }
    smb.onSelect = { [weak self] share, folder, profile in
      guard let self else { return }
      self.sourceEditorReturnsToSavedSources = false
      do { try share.validateCurrentMount() }
      catch { self.notice = error.localizedDescription; Task { await SMBMountClient.disconnect(share) }; return }
      self.sourceSwitchID = UUID()
      let firstSelection = self.sourceNeedsSetup
      self.sourceNeedsSetup = false
      if let profile { self.persistSourceSelection(LibrarySourceSelection(smbProfileID: profile.id), title: profile.address) }
      else if firstSelection {
        self.persistSourceSelection(LibrarySourceSelection(path: nil))
      }
      self.activeSMBShares.append(share)
      ArtworkRefresh.shared.setSMBShares(self.activeSMBShares)
      self.currentSMBBoundary = share.mount
      self.smbMountInvalid = false
      self.currentSMBProfile = profile
      if let profile { self.networkRecovery.activate(profile) } else { self.networkRecovery.deactivate() }
      self.currentSMBAddress = profile?.address ?? self.smb.address
      self.mediaRoot = folder.path
      self.libraryIndexedAt = nil
      self.libraryIndexError = nil
      self.navigate(.library)
      self.applyLibraryItems([])
      if let profile {
        let attempt = UUID()
        self.libraryScanID = attempt
        self.libraryRefreshing = true
        Task {
          do {
            if let snapshot = try await self.smbLibraryIndex.load(profile: profile) {
              try share.validateCurrentMount()
              let items = try snapshot.binding(profile: profile, mount: share.mount)
              guard self.libraryScanID == attempt, self.currentSMBBoundary == share.mount else { return }
              self.applyLibraryItems(items)
              self.libraryIndexedAt = snapshot.scannedAt
            }
          } catch { if self.libraryScanID == attempt {
            self.libraryIndexError = error.localizedDescription
            if (error as? SMBFailure)?.stage == .mountValidation { self.markSMBMountUnavailable(error) }
          } }
          guard self.libraryScanID == attempt, self.currentSMBBoundary == share.mount else { return }
          if self.smbMountInvalid { self.libraryRefreshing = false; return }
          self.scanLibrary()
        }
      } else { self.scanLibrary() }
    }
    login.onMediaSessionRevoked = { [weak self] in
      guard let self else { return }
      for host in FirstPartyMediaScope.quarkHosts { self.revokedMediaSessionScopes.insert("mtv.quark@" + host) }
      self.mediaSessionConsent = nil
      if self.nativeMedia.item?.reference?.hasPrefix("quark:") == true { self.nativeMedia.close() }
      Task { await CloudPhotos.shared.revoke() }
      if self.playingItem?.source == "mtv.quark" { self.stopPlayback() }
    }
    login.onDismiss = { [weak self] plugin, changed in
      guard let self, self.section == .bilibili, self.activePlugin?.id == plugin.id else { return }
      let resume = self.resumeModuleOnLoginDismiss
      self.resumeModuleOnLoginDismiss = false
      if changed || resume {
        self.loadModule(
          action: self.search.isEmpty ? "browse" : "search", input: ["query": self.search])
      }
    }
  }
  func start() {
    phoneCompanion.start(attachedTo: self)
    restartHeroCarouselTimer()
    systemVolumeObserver = SystemVolumeObserver { [weak self] state in
      guard let self else { return }
      self.observedSystemVolume = state.volume; self.observedSystemMute = state.muted
      self.nativeMedia.systemVolumeScale = self.systemPlaybackGain
      if self.playbackPresented { self.setPlaybackVolume(self.playbackVolume) }
    }
    nativeMediaSubscription = nativeMedia.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    externalApp.onIssue = { [weak self] message in self?.notice = message }
    externalAppSubscription = externalApp.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    historySubscription = continueWatching.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    continueWatching.onUpdate = { [weak self] previous in self?.historyDidUpdate(previous) }
    continueWatching.onOpen = { [weak self] entry in self?.openSavedContent(entry.context, shelf: .history) }
    watchlistSubscription = watchlist.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    itemActionsSubscription = itemActions.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    bluetoothSubscription = bluetooth.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    wifiSubscription = wifi.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    detailShelfSubscription = detailShelf.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    deepSeekHarnessSubscription = deepSeekHarness.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    deepSeekHarness.attach(model: self)
    wifi.onRequestPassword = { [weak self] ssid in self?.showWiFiPasswordEntry(ssid: ssid) }

    watchlist.onUpdate = { [weak self] previous in self?.watchlistDidUpdate(previous) }
    watchlist.onOpen = { [weak self] context in self?.openSavedContent(context, shelf: .watchlist) }
    if !CommandLine.arguments.contains("--ui-smoke") {
      networkPath.start { [weak self] reachable in Task { @MainActor in self?.handleNetworkPath(reachable: reachable) } }
    }
    pointerMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] event in
      if event.window?.identifier?.rawValue == "MTVMainWindow" {
        TVPointerFocus.pointerMoved()
        if self?.playbackPresented == true { self?.showPlayerControls() }
      }
      return event
    }
    do {
      let catalog = try PluginCatalog.load(
        root: PluginClient.root, developerMode: CommandLine.arguments.contains("--developer-mode"))
      plugins = catalog.plugins
      pluginIssues = catalog.issues
    } catch { pluginIssues = [error.localizedDescription] }
    Task { await reloadPluginCatalog() }
    if !CommandLine.arguments.contains("--ui-smoke") {
      Task(priority: .utility) { await BilibiliDeviceIdentity.shared.warmUpIfNeeded() }
    }
    volumeMonitor = NSEvent.addLocalMonitorForEvents(matching: .systemDefined) { [weak self] event in
      guard let self, NSApp.isActive, NSApp.keyWindow?.attachedSheet == nil,
        (self.playbackPresented || self.nativeMedia.item?.kind == .audio), event.subtype.rawValue == 8,
        AudioOutputHardware.needsApplicationVolume(),
        (self.observedSystemVolume == nil || !AudioOutputHardware.targetVolumeContext().isSystemDefault) else { return event }
      let key = (event.data1 >> 16) & 0xffff, state = (event.data1 >> 8) & 0xff
      guard [0, 1, 7].contains(key) else { return event }
      if self.nativeMedia.item?.kind == .audio {
        if state == 0x0a { self.nativeMedia.volumeKey(key) }; return nil
      }
      if state == 0x0a {
        if key == 7 { self.togglePlaybackMute() }
        else { self.adjustPlaybackVolume(key == 0 ? 0.0625 : -0.0625) }
      }
      return nil
    }
    returnGestureMonitor = NSEvent.addLocalMonitorForEvents(matching: [.swipe, .rightMouseUp, .otherMouseUp]) { [weak self] event in
      guard NSApp.isActive, event.window?.identifier?.rawValue == "MTVMainWindow",
        event.window?.attachedSheet == nil else { return event }
      if event.type == .rightMouseUp || (event.type == .otherMouseUp && event.buttonNumber == 3)
        || (event.type == .swipe && event.deltaX > 0 && abs(event.deltaX) > abs(event.deltaY)) {
        self?.handle(.back); return nil
      }
      return event
    }
    keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
      if CommandLine.arguments.contains("--ui-smoke") {
        self?.smokeKeyRoute = [
          "active": String(NSApp.isActive),
          "eventWindow": event.window?.identifier?.rawValue ?? "nil",
          "keyWindow": NSApp.keyWindow?.identifier?.rawValue ?? "nil",
          "sheet": String(event.window?.attachedSheet != nil),
          "keyCode": String(event.keyCode),
        ]
      }
      let voiceWindow = event.window ?? NSApp.keyWindow
      if NSApp.isActive, voiceWindow?.identifier?.rawValue == "MTVMainWindow",
        voiceWindow?.attachedSheet == nil, let self {
        if self.dictationKey.routeEvent(
          event,
          keyboardVisible: self.keyboardVisible,
          keyboardSecret: self.keyboardSecret,
          loginPresented: self.login.isPresented,
          onDictation: { self.requestSystemDictation() },
          onAssistant: { self.deepSeekHarness.handleRemoteVoiceKeyPressed() }
        ) { return nil }
      }
      guard event.type == .keyDown else { return event }
      guard NSApp.isActive, event.window?.identifier?.rawValue == "MTVMainWindow",
        event.window?.attachedSheet == nil
      else { return event }
      if event.modifierFlags.contains(.command) {
        if event.charactersIgnoringModifiers?.lowercased() == "k" {
          self?.deepSeekHarness.openOverlay()
          return nil
        }
        return event
      }
      let action: InputAction?
      if let navigation = TVKeyBindings.navigationAction(keyCode: event.keyCode, keyboardVisible: self?.keyboardVisible == true) {
        action = navigation
      } else {
        if event.charactersIgnoringModifiers == "\u{F729}" {
          action = .home
        } else if let text = event.characters, !text.isEmpty,
          text.unicodeScalars.allSatisfy({
            !$0.properties.isDefaultIgnorableCodePoint && $0.value >= 32 && $0.value < 0xF700
          })
        {
          if self?.keyboardVisible == true {
            action = .text(text)
          } else if text == "a", self?.deepSeekHarness.isOverlayPresented != true, self?.deepSeekHarness.isSettingsPresented != true {
            self?.deepSeekHarness.openOverlay()
            return nil
          } else if text == "c" {
            action = .menu
          } else if text == " " {
            action = .select
          } else {
            action = nil
          }
        } else {
          action = nil
        }
      }
      if let action {
        self?.handle(action)
        return nil
      }
      return event
    }
    // Navigation is usable before any asynchronous library restore, including
    // first launch without a source and isolated tests. Count the voice action.
    rebuildFocus(reset: true)
    libraryMaintenance.start(model: self)
    startInstalledAppsWatchers()
    // Isolated owned-fixture tests do not need access to the user's real disk.
    // The full suite and ordinary launch still initialize the selected source.
    if CommandLine.arguments.contains("--ui-smoke"),
      ["--documentation-preview", "--system-dictation-only", "--system-text-input-only", "--owned-regression", "--source-management-only", "--modern-playback-only", "--tv-refinement-only", "--player-timeline-only", "--playback-quality-only", "--bilibili-playback-only", "--library-maintenance-only", "--library-organization-only", "--chrome-login-only"].contains(where: CommandLine.arguments.contains) {
      return
    }
    initializeLibrarySource()
  }
  func initializeLibrarySource() {
    networkRecovery.deactivate()
    libraryCommitTask?.cancel()
    libraryScanWorker?.cancel()
    libraryScanTimeout?.cancel()
    let attempt = UUID()
    libraryScanID = attempt
    libraryRefreshing = true
    let store = sourceStore
    let smoke = CommandLine.arguments.contains("--ui-smoke")
    let fresh = smoke && (CommandLine.arguments.contains("--fresh-install-smoke") || CommandLine.arguments.contains("--smb-offline-startup-read"))
    let legacy = fresh ? nil : UserDefaults.standard.string(forKey: "mediaRoot")
    let migrationIndex = fresh ? libraryIndex : LibraryIndexStore()
    Task {
      do {
        if smoke && !fresh, try await store.load() == nil, let normal = try await LibrarySourceStore().load() {
          try await store.save(normal)
        }
        let saved = try await store.resolve(legacyPath: legacy, index: migrationIndex)
        guard libraryScanID == attempt else { return }
        sourceError = nil
        sourceNeedsSetup = saved == nil
        if let profileID = saved?.smbProfileID {
          let profiles = try await smb.profileStore.load()
          guard let profile = profiles.first(where: { $0.id == profileID }) else { throw MTVError.message("已选 NAS 连接不存在，请重新选择来源") }
          let snapshot = try await smbLibraryIndex.load(profile: profile)
          guard libraryScanID == attempt else { return }
          currentSMBProfile = profile; currentSMBBoundary = nil; currentSMBAddress = profile.address
          mediaRoot = ""
          applyLibraryItems(snapshot?.offlineItems() ?? [])
          libraryIndexedAt = snapshot?.scannedAt
          libraryStatus = snapshot == nil ? L("NAS 尚未连接；连接后建立资料库") : L("NAS 尚未连接；已恢复 \(snapshot!.records.count) 个缓存条目")
          if let skipped = snapshot?.artworkSkippedCount, skipped > 0 { libraryStatus += L("；\(skipped) 张封面未缓存") }
          libraryNeedsAttention = true
          libraryRefreshing = false
          launchLog.notice("Offline NAS index restored; entries=\(snapshot?.records.count ?? 0)")
          await releaseInactiveSMBShares()
        } else if let saved, let path = saved.path {
          currentSMBProfile = nil; currentSMBBoundary = nil; currentSMBAddress = ""
          mediaRoot = path
          launchLog.notice("Library source restored; origin=\(saved.origin.rawValue, privacy: .public)")
          restoreLibraryFromIndex()
        } else {
          currentSMBProfile = nil; currentSMBBoundary = nil; currentSMBAddress = ""
          mediaRoot = ""
          applyLibraryItems([])
          libraryStatus = ""; libraryIndexedAt = nil; libraryNeedsAttention = false
          libraryRefreshing = false
          if saved == nil {
            if !CommandLine.arguments.contains("--ui-smoke"), !UserDefaults.standard.bool(forKey:"mtv.setup.seen") { presentSetupGuide() }
            else { presentSourceSetup() }
          }
        }
      } catch {
        guard libraryScanID == attempt else { return }
        libraryRefreshing = false
        currentSMBProfile = nil; currentSMBBoundary = nil; currentSMBAddress = ""
        mediaRoot = ""; applyLibraryItems([])
        sourceError = error.localizedDescription
        sourceNeedsSetup = true
        presentSourceSetup()
      }
    }
  }
  func presentSourceSetup() { sourceSetup.present() }
  /// Removing the active folder changes MTV's selection only. Cached indexes,
  /// media files, NAS credentials and watch history remain on disk.
  func removedLibrarySource(_ removed: SavedLibrarySource, remaining: [SavedLibrarySource]) {
    let active = currentSMBProfile.map { LibrarySourceSelection(smbProfileID: $0.id) }
      ?? LibrarySourceSelection(path: mediaRoot.isEmpty ? nil : mediaRoot)
    guard removed.matches(active) else { return }
    if playbackPresented || preparingPlayback { stopPlayback() }
    libraryMaintenance.sourceChanged()
    sourceSwitchID = UUID()
    pendingOverviewItem = nil
    libraryOverview.close()
    libraryScanID = UUID()
    libraryScanWorker?.cancel(); libraryScanTimeout?.cancel(); libraryCommitTask?.cancel()
    libraryRefreshing = false
    currentSMBBoundary = nil; currentSMBProfile = nil; currentSMBAddress = ""
    smbMountInvalid = false; networkRecovery.deactivate(); pendingSMBPlayback = nil
    mediaRoot = ""; libraryIndexedAt = nil; libraryIndexError = nil
    libraryNeedsAttention = false; sourceNeedsSetup = false
    libraryPath = []; libraryHistory = []
    libraryStatus = L("选择或添加影片文件夹")
    applyLibraryItems([])
    // An explicit empty choice prevents legacy preferences or the old index
    // from migrating the just-removed folder back into the source list.
    persistSourceSelection(LibrarySourceSelection(path: nil))
    if let fallback = remaining.first(where: { source in
      guard let path = source.path else { return false }
      var directory: ObjCBool = false
      return FileManager.default.fileExists(atPath: path, isDirectory: &directory) && directory.boolValue
    }) ?? remaining.first(where: { $0.smbProfileID != nil }) {
      selectSavedSource(fallback.selection, title: fallback.title)
    }
    Task { await releaseInactiveSMBShares() }
  }
  func presentSavedSources() {
    let current: LibrarySourceSelection?
    if let profile = currentSMBProfile { current = LibrarySourceSelection(smbProfileID: profile.id) }
    else if currentSMBBoundary == nil, !mediaRoot.isEmpty { current = LibrarySourceSelection(path: mediaRoot) }
    else { current = nil }
    savedSources.present(current: current, title: currentSMBProfile?.address
      ?? URL(fileURLWithPath: mediaRoot).lastPathComponent.nonEmptySourceTitle)
  }
  func selectSavedSource(_ selection: LibrarySourceSelection, title: String = "NAS", opening itemID: String? = nil, returnTo: SavedContentReturn? = nil) {
    pendingOverviewItem = nil
    savedSources.close()
    let switchID = UUID()
    sourceSwitchID = switchID
    if let path = selection.path {
      stopPlayback(); useLocalRoot(URL(fileURLWithPath: path, isDirectory: true), title: title)
      if let itemID { pendingOverviewItem = (selection, itemID, sourceSwitchID, returnTo) }
      return
    }
    guard let profileID = selection.smbProfileID else { return }
    Task {
      do {
        let profiles = try await smb.profileStore.load()
        guard sourceSwitchID == switchID else { return }
        guard profiles.contains(where: { $0.id == profileID }) else {
          throw MTVError.message("此来源的 NAS 连接已删除，请重新添加或移除该来源")
        }
        stopPlayback()
        persistSourceSelection(selection, title: title)
        let request = sourceSaveID
        await waitForSourceSave()
        guard sourceSwitchID == switchID, sourceSaveID == request else { return }
        guard try await sourceStore.load() == selection else { return }
        guard sourceSwitchID == switchID else { return }
        navigate(.library)
        initializeLibrarySource()
        if let itemID { pendingOverviewItem = (selection, itemID, sourceSwitchID, returnTo) }
      } catch { if sourceSwitchID == switchID { sourceError = error.localizedDescription } }
    }
  }
  func reloadPluginCatalog() async {
    let attempt = UUID(); pluginCatalogGeneration = attempt
    do {
      let developer = CommandLine.arguments.contains("--developer-mode")
      let bundled = try PluginCatalog.load(root: PluginClient.root, developerMode: developer)
      let examples = Bundle.main.resourceURL!.appendingPathComponent("ExamplePlugins")
      if FileManager.default.fileExists(atPath:examples.path) {
        let source=(try? PluginSourceServices.configuration.get())?.first
        try await PluginClient.packages.installExamplesOnce(from:examples,origin:source.map { PluginInstallationOrigin(kind:"bundled",source:$0) })
      }
      let installed = try await PluginClient.packages.catalog(developerMode: developer)
      guard pluginCatalogGeneration == attempt else { return }
      let hasBuiltInSteam = bundled.plugins.contains { $0.id == "mtv.steam" }
      plugins = (bundled.plugins + installed.plugins).filter { plugin in
        if hasBuiltInSteam && plugin.id == "community.steam" { return false }
        return true
      }
      pluginIssues = bundled.issues + installed.issues
      if let id = activePlugin?.id { activePlugin = plugins.first { $0.id == id } }
      rebuildFocus()
    } catch { if pluginCatalogGeneration == attempt { pluginIssues = [error.localizedDescription] } }
  }
  private func openSavedContent(_ context: PlaybackHistoryContext, shelf: SavedShelf) {
    let attempt = UUID(); historyOpenID = attempt
    let destination = SavedContentReturn(shelf: shelf, id: context.id)
    Task {
      do {
        guard historyOpenID == attempt, section == .home, detail == nil, hasSavedContent(context.id, shelf: shelf) else { return }
        if let selection = context.librarySource {
          let active = currentSMBProfile.map { LibrarySourceSelection(smbProfileID: $0.id) } ?? LibrarySourceSelection(path: mediaRoot)
          let same = active.path == selection.path && active.smbProfileID == selection.smbProfileID
          var reusable = same
          if same, let profile = currentSMBProfile { reusable = try await smb.profileStore.load().contains(profile) }
          let saved = try await savedSources.store.load().first { $0.matches(selection) }
          guard historyOpenID == attempt, section == .home, detail == nil, !keyboardVisible,
            continueWatching.menuID == nil, watchlist.menuID == nil, hasSavedContent(context.id, shelf: shelf) else { return }
          if reusable, let item = library.first(where: { $0.id == context.mediaID }) {
            navigate(.library); selectContent(item); savedContentReturn = destination
          } else if let saved { selectSavedSource(selection, title: saved.title, opening: context.mediaID, returnTo: destination) }
          else { notice = "此条目的影片来源已移除。可重新添加来源，或从片单移除此卡片。" }
        } else {
          guard historyOpenID == attempt, section == .home, hasSavedContent(context.id, shelf: shelf),
            let plugin = plugins.first(where: { $0.id == context.sourceID }), plugin.isAvailable,
            plugin.manifest.capabilities.contains(shelf.capability), plugin.manifest.capabilities.contains("resolve") else {
            notice = "此内容模块已移除、停用或不再支持保存的条目。"; return
          }
          openModule(plugin, initialDetail: MediaItem(id: context.mediaID, title: context.title, subtitle: context.subtitle,
            poster: savedContentPoster(context, capability: shelf.capability), source: plugin.id,
            reference: context.reference, collectionReference: context.collectionReference))
          savedContentReturn = destination
        }
      } catch { if historyOpenID == attempt { notice = "无法打开保存的内容：" + error.localizedDescription } }
    }
  }
  func quiescePlugin(_ id: String) {
    PluginClient.cancel(pluginID: id)
    externalApp.cancel(pluginID:id)
    NativeLibrary.shared.release(pluginID:id)
    if login.plugin?.id == id { login.close(reload: false) }
    let opened = section == .bilibili && activePlugin?.id == id
    if playbackSourceID == id || (opened && preparingPlayback) { stopPlayback() }
    if opened {
      loadTask?.cancel(); moduleGeneration = UUID(); playbackRequestID = UUID()
      loading = false; navigate(.extensions)
    }
  }
  private func choosePluginUsingSystemPanel() {
    let panel = NSOpenPanel(); panel.canChooseFiles = false; panel.canChooseDirectories = true
    panel.message = "选择包含 manifest.json 与 plugin.js 的插件文件夹"
    panel.begin { [weak self] result in if result == .OK, let directory = panel.url { self?.pluginManager.prepare(directory) } }
  }
  func presentLibraryOverview(reload: Bool = true) {
    overviewOpenID = UUID()
    pendingOverviewItem = nil
    sourceSwitchID = UUID()
    let current = currentSMBProfile.map { LibrarySourceSelection(smbProfileID: $0.id) }
      ?? (mediaRoot.isEmpty ? nil : LibrarySourceSelection(path: mediaRoot))
    let store = LibraryOverviewStore(sources: savedSources.store, local: libraryIndex,
      nas: smbLibraryIndex, profiles: smb.profileStore)
    libraryOverview.present(store: store, remember: savedSources.store, current: current,
      title: currentSMBProfile?.address ?? URL(fileURLWithPath: mediaRoot).lastPathComponent.nonEmptySourceTitle,
      matches: metadataRecords, reload: reload)
  }
  private func openOverviewSource(_ source: SavedLibrarySource, itemID: String?) {
    let overview = libraryOverview
    let attempt = UUID(); overviewOpenID = attempt
    Task {
      do {
        let present = try await savedSources.store.load().contains(source)
        guard overviewOpenID == attempt, overview.isPresented else { return }
        guard present else {
          notice = "此来源已发生变化，请刷新资料库总览。"; return
        }
        let active = currentSMBProfile.map { LibrarySourceSelection(smbProfileID: $0.id) }
          ?? LibrarySourceSelection(path: mediaRoot)
        var reuseCurrent = source.matches(active)
        if reuseCurrent, let id = source.smbProfileID {
          let latest = try await smb.profileStore.load().first { $0.id == id }
          guard overviewOpenID == attempt, overview.isPresented else { return }
          reuseCurrent = latest != nil && latest == currentSMBProfile
        }
        let selected = itemID.flatMap { id in (libraryCatalog.root + library).first { $0.id == id } }
        if reuseCurrent, itemID == nil || selected != nil {
          overview.close()
          navigate(.library)
          if let selected { selectContent(selected) }
          returnToOverview = true
          return
        }
        overview.close()
        selectSavedSource(source.selection, title: source.title, opening: itemID)
        returnToOverview = true
      } catch { if overviewOpenID == attempt, overview.isPresented { notice = "无法打开来源：" + error.localizedDescription } }
    }
  }
  func reconnectSMB() {
    if let profile = currentSMBProfile { smb.present(profileID: profile.id) }
    else if !currentSMBAddress.isEmpty { smb.present(); smb.newConnection(); smb.address = currentSMBAddress }
  }
  func handleNetworkPath(reachable: Bool) {
    switch networkRecovery.update(reachable: reachable) {
    case .none: return
    case .offline(let id):
      guard let profile = currentSMBProfile, profile.id == id, currentSMBBoundary != nil else { return }
      let namespace = try? SMBMediaIdentity.namespace(profile)
      let ownsPlayback = playbackSourceID == "local" && namespace.map { currentMediaID?.hasPrefix($0 + "\nfile:") == true } == true
      let resume = ownsPlayback && !paused ? currentMediaID : nil
      if ownsPlayback { stopPlayback() }
      if let resume { pendingSMBPlayback = PendingSMBPlayback(id: resume, fromBeginning: false) }
      libraryCommitTask?.cancel(); libraryScanWorker?.cancel(); libraryScanTimeout?.cancel()
      let attempt = UUID(); libraryScanID = attempt
      currentSMBBoundary = nil; mediaRoot = ""; libraryRefreshing = false
      let old = rawLibrary.map { original -> MediaItem in
        var item = original; item.url = nil; item.localMetadata?.sourceReachable = false
        if item.poster.flatMap(URL.init(string:))?.isFileURL == true { item.poster = nil }
        if item.localMetadata?.seriesPoster.flatMap(URL.init(string:))?.isFileURL == true { item.localMetadata?.seriesPoster = nil }
        return item
      }
      applyLibraryItems(old, preservingPosition: true)
      libraryStatus = profile.allowsAutomaticReconnect ? L("网络已断开；保留缓存，恢复后尝试一次重连。") : L("网络已断开；保留缓存，可手动重新连接。")
      libraryNeedsAttention = true
      Task {
        do {
          if let snapshot = try await smbLibraryIndex.load(profile: profile) {
            guard libraryScanID == attempt else { return }
            applyLibraryItems(snapshot.offlineItems(), preservingPosition: true)
          }
        } catch { if libraryScanID == attempt { libraryIndexError = error.localizedDescription } }
        await releaseInactiveSMBShares()
      }
    case .reconnect(let id):
      guard let profile = currentSMBProfile, profile.id == id, needsSMBReconnect,
        !keyboardVisible, !login.isPresented, !sourceSetup.isPresented, !savedSources.isPresented, !smb.isPresented,
        !playbackPresented && !preparingPlayback else { networkRecovery.failed(); return }
      libraryStatus = L("网络已恢复，正在尝试重新连接 NAS")
      smb.reconnectAutomatically(expected: profile)
    }
  }
  func continueWithoutLocalSource(destination: Section) {
    if sourceNeedsSetup {
      sourceNeedsSetup = false
      libraryScanID = UUID()
      libraryRefreshing = false
      mediaRoot = ""
      persistSourceSelection(LibrarySourceSelection(path: nil))
    }
    sourceSetup.close()
    navigate(destination)
  }
  private func persistSourceSelection(_ selection: LibrarySourceSelection, title: String? = nil) {
    let previous = sourceSaveTask
    let store = sourceStore
    let sources = savedSources.store
    let sourceTitle = title ?? selection.path.map { URL(fileURLWithPath: $0).lastPathComponent.nonEmptySourceTitle } ?? "NAS"
    let request = UUID()
    sourceSaveID = request
    savingSource = true
    sourceSaveTask = Task {
      await previous?.value
      do {
        try await store.save(selection)
        if sourceSaveID == request { sourceError = nil }
        if selection.path != nil || selection.smbProfileID != nil {
          do { _ = try await sources.remember(selection, title: sourceTitle) }
          catch { if sourceSaveID == request { sourceError = "当前来源已保存，但来源清单未更新：" + error.localizedDescription } }
        }
      } catch {
        if sourceSaveID == request { sourceError = "本次来源未能保存：" + error.localizedDescription }
      }
      if sourceSaveID == request { savingSource = false }
    }
  }
  func waitForSourceSave() async { await sourceSaveTask?.value }
  func presentLibraryBrowse() {
    guard section == .library, libraryPath.isEmpty else { return }
    libraryBrowser.present(libraryBrowseOptions)
  }
  func applyLibraryBrowse(_ options: LibraryBrowseOptions) {
    let offset = mediaFocusOffset
    let index = (focus.row - offset) * gridColumns + focus.column
    let selected = focus.row >= offset && visibleItems.indices.contains(index) ? visibleItems[index].id : nil
    libraryBrowseOptions = options; rootBrowseCache = nil
    if !CommandLine.arguments.contains("--ui-smoke") {
      UserDefaults.standard.set(options.kind.rawValue, forKey: "mtv.library.kind")
      UserDefaults.standard.set(options.order.rawValue, forKey: "mtv.library.order")
      UserDefaults.standard.set(options.reversed, forKey: "mtv.library.reversed")
    }
    rebuildFocus()
    if let selected, let location = visibleItems.firstIndex(where: { $0.id == selected }) {
      focus.select(row: offset + location / gridColumns, column: location % gridColumns)
    } else if !visibleItems.isEmpty { focus.select(row: offset, column: 0) }
    else { focus.select(row: offset, column: 0) }
  }
  func rebuildFocus(reset: Bool = false) {
    let position = (focus.row, focus.column)
    switch section {
    case .home:
      var rows: [Int] = [5, 1, homePlugins.count + 2]
      if !continueWatching.entries.isEmpty { rows.append(continueWatching.entries.count) }
      if !watchlist.entries.isEmpty { rows.append(watchlist.entries.count) }
      rows.append(contentsOf: mediaRows.map(\.count))
      focus.rows = rows
    case .library:
      let gridRows = mediaRows.map(\.count)
      focus.rows = [navigationItemCount] + (gridRows.isEmpty ? [1] : gridRows)
    case .bilibili:
      var rows: [Int] = [navigationItemCount]
      if hasContextSidebar {
        let gridRows = mediaRows.map(\.count)
        if gridRows.isEmpty && !moduleHasFooter {
          rows.append(1)
        } else {
          rows.append(contentsOf: gridRows)
        }
        if moduleHasFooter { rows.append(1) }
      } else {
        if moduleHasToolbarRow {
          let actionColumns: Int
          if moduleIsStreamlined {
            actionColumns = 1
          } else {
            actionColumns = (bilibiliToolbarHasPrimary ? 1 : 0) + (activePlugin?.manifest.authentication == nil ? 0 : 1) + (moduleSupportsLookup ? 1 : 0)
          }
          rows.append(actionColumns)
        }
        rows.append(contentsOf: mediaRows.map(\.count))
        if moduleHasFooter { rows.append(1) }
      }
      focus.rows = rows
    case .extensions: focus.rows = [navigationItemCount] + appPluginRows.map(\.count) + installedAppRows.map(\.count)
    case .settings: focus.rows = [navigationItemCount] + TVSetting.groups.map(\.count)
    }
    focus.rows[0] = navigationItemCount
    focus.select(
      row: reset ? 0 : position.0,
      column: reset ? (navigationTabIndex) : position.1)
  }
  func restoreLibraryFromIndex() {
    guard !mediaRoot.isEmpty else { libraryRefreshing = false; return }
    let attempt = UUID()
    libraryScanID = attempt
    libraryRefreshing = true
    let root = URL(fileURLWithPath: mediaRoot, isDirectory: true)
    let index = libraryIndex
    Task {
      do {
        if let snapshot = try await index.load(root: root) {
          guard libraryScanID == attempt else { return }
          scanIncremental = snapshot.incrementalState; scanIncrementalContext = root.path
          applyLibraryItems(snapshot.items)
          libraryIndexedAt = snapshot.scannedAt
          libraryStatus = L("已显示上次索引，正在刷新")
          launchLog.notice("Library index restored; entries=\(snapshot.items.count)")
        }
      } catch {
        guard libraryScanID == attempt else { return }
        libraryIndexError = error.localizedDescription
      }
      guard libraryScanID == attempt else { return }
      scanLibrary(showFailure: false)
    }
  }
  func scanLibrary(showFailure: Bool = true, limit: Int = LibraryScanner.defaultLimit, forceFull: Bool = false) {
    if needsSMBReconnect { reconnectSMB(); return }
    guard !mediaRoot.isEmpty else { presentSourceSetup(); return }
    let verifiedShare: MountedSMBShare?
    do { verifiedShare = try currentValidatedSMBShare(currentSMBBoundary) }
    catch { markSMBMountUnavailable(error); if showFailure { notice = error.localizedDescription }; return }
    libraryCommitTask?.cancel()
    libraryScanWorker?.cancel()
    libraryScanTimeout?.cancel()
    libraryRefreshing = true
    libraryNeedsAttention = false
    let scanID = UUID()
    libraryScanID = scanID
    let root = URL(fileURLWithPath: mediaRoot, isDirectory: true)
    let boundary = currentSMBBoundary
    let profile = currentSMBProfile
    let context = profile.flatMap { try? SMBMediaIdentity.namespace($0) }.map { $0 + "\n" + root.path } ?? root.path
    let priorState = scanIncrementalContext == context ? scanIncremental : nil
    let previous = !forceFull ? priorState : nil
    let previousItems = rawLibrary
    let index = libraryIndex
    let smbIndex = smbLibraryIndex
    let startedAt = Date()
    libraryScanObservation = LibraryScanObservation(id: scanID, root: root.path, startedAt: startedAt.timeIntervalSince1970)
    libraryStatus = rawLibrary.isEmpty ? L("正在扫描影片") : L("正在刷新，现有影片仍可浏览")
    let progress: @Sendable (Int) -> Void = { [weak self] count in
      guard let self else { return }
      Task { @MainActor [weak self] in
        guard let self, self.libraryScanID == scanID, self.libraryRefreshing,
          self.libraryScanWorker != nil else { return }
        self.libraryStatus = L("正在扫描，已识别 \(count) 个影片文件；现有影片仍可浏览")
      }
    }
    let companionSources = savedSources.store
    let worker = Task.detached(priority: .utility) {
      func scan() throws -> LibraryScanResult { try LibraryScanner.scanResult(root: root, limit: limit, allowedResolvedRoot: boundary, previous: previous, progress: progress) }
      let result: LibraryScanResult
      if let verifiedShare { result = try verifiedShare.withCurrentMount(scan) }
      else { result = try scan() }
      if let boundary, let profile { return try result.withSMBIdentity(profile: profile, mount: boundary) }
      if boundary == nil {
        var companions: [MediaItem] = []
        for entry in (try? await companionSources.load()) ?? [] {
          try Task.checkCancellation()
          guard companions.count < 10_000, let path = entry.path, path != root.path else { continue }
          if let snapshot = try? await index.load(root: URL(fileURLWithPath: path)) { companions += snapshot.items.prefix(10_000 - companions.count) }
        }
        return LibraryLinkedMetadata.apply(result, companions: companions, root: root)
      }
      return result
    }
    libraryScanWorker = worker
    libraryScanTimeout = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(30)) } catch { return }
      guard let self, self.libraryScanID == scanID else { return }
      worker.cancel()
      self.libraryScanObservation?.phase = "timeout"
      self.libraryScanObservation?.completedAt = Date().timeIntervalSince1970
      self.libraryScanID = UUID()
      self.libraryRefreshing = false
      self.libraryStatus = L("扫描超时；保留已有索引，可检查磁盘后重新扫描")
      if self.currentSMBProfile != nil { self.networkRecovery.failed() }
      self.libraryNeedsAttention = true
    }
    libraryCommitTask = Task {
      do {
        let result = try await worker.value
        try Task.checkCancellation()
        guard libraryScanID == scanID else { return }
        try verifiedShare?.validateCurrentMount()
        libraryScanWorker = nil
        libraryScanObservation?.phase = result.limited ? "limited" : "readComplete"
        libraryScanObservation?.entries = result.items.count
        libraryScanObservation?.unavailable = result.unavailableCount
        libraryScanObservation?.limited = result.limited
        launchLog.notice("Library scan observed; entries=\(result.items.count) unavailable=\(result.unavailableCount) limited=\(result.limited)")
        libraryScanTimeout?.cancel()
        if result.limited {
          if rawLibrary.isEmpty { applyLibraryItems(result.items) }
          libraryStatus = L("扫描超过 \(limit) 个文件，未替换索引；请选择更小的影片目录")
          libraryNeedsAttention = true
        } else {
          scanIncremental = result.incremental; scanIncrementalContext = context
          libraryReusedCount = result.reusedCount; libraryNFOReadCount = result.nfoReadCount
          launchLog.notice("Incremental scan; reused=\(result.reusedCount) nfoReads=\(result.nfoReadCount) full=\(forceFull)")
          let catalogItems = result.catalogItems(preserving: rawLibrary)
          ArtworkRefresh.shared.invalidate(LibraryArtworkChanges.changed(previous: priorState, current: result.incremental,
            oldItems: rawLibrary, newItems: catalogItems, force: forceFull))
          let retainedMetadata = result.metadataReadFailureIDs.intersection(Set(rawLibrary.map(\.id))).count
          libraryMetadataFailureCount = result.metadataReadFailureIDs.count
          applyLibraryItems(catalogItems, preservingPosition: true)
          libraryMaintenance.enrich(model: self)
          if let pending = pendingOverviewItem, pending.generation == sourceSwitchID {
            pendingOverviewItem = nil
            notice = "所选内容已不在此来源中，请返回资料库总览刷新。"
          }
          libraryStatus = result.unavailableCount == 0
            ? L("已刷新 \(catalogItems.count) 个影片文件")
            : L("已更新目录，\(result.unavailableCount) 个片源离线；已保留条目，请检查磁盘或链接")
          if !result.metadataReadFailureIDs.isEmpty {
            libraryStatus += L("；\(result.metadataReadFailureIDs.count) 项资料读取失败，其中 \(retainedMetadata) 项沿用缓存")
          }
          libraryNeedsAttention = result.unavailableCount > 0 || !result.metadataReadFailureIDs.isEmpty
          if boundary == nil {
            do {
              let saved = try await index.save(items: catalogItems, root: root, scannedAt: startedAt, incremental: result.incremental?.manifest)
              guard libraryScanID == scanID else { return }
              libraryIndexedAt = saved ? startedAt : try await index.load(root: root)?.scannedAt
              libraryIndexError = nil
              launchLog.notice("Library index ready; entries=\(catalogItems.count)")
            } catch {
              guard libraryScanID == scanID else { return }
              libraryIndexError = error.localizedDescription
            }
          } else if let boundary, let profile {
            do {
              guard let verifiedShare else { throw SMBFailure.mountChanged(3) }
              let outcome = try await smbIndex.saveDetailed(catalogItems, profile: profile, mount: boundary, scannedAt: startedAt, verifying: verifiedShare)
              guard libraryScanID == scanID else { return }
              libraryIndexedAt = startedAt; libraryIndexError = nil
              if outcome.artworkSkipped > 0 {
                libraryStatus += L("；\(outcome.artworkSkipped) 张封面未缓存")
                libraryNeedsAttention = true
              }
            } catch {
              guard libraryScanID == scanID else { return }
              if (error as? SMBFailure)?.stage == .mountValidation { throw error }
              libraryIndexError = error.localizedDescription
            }
          }
        }
      } catch {
        if libraryScanID == scanID {
          if (error as? SMBFailure)?.stage == .mountValidation {
            scanIncremental = priorState; scanIncrementalContext = priorState == nil ? nil : context
            applyLibraryItems(previousItems, preservingPosition: true); markSMBMountUnavailable(error)
          }
          libraryScanTimeout?.cancel()
          libraryStatus = L("影片目录暂不可用；保留已有索引")
          if currentSMBProfile != nil { networkRecovery.failed() }
          libraryNeedsAttention = true
          let error = error as NSError
          libraryScanObservation?.phase = "failed"
          libraryScanObservation?.failureDomain = error.domain
          libraryScanObservation?.failureCode = error.code
          launchLog.notice("Library scan failed; domain=\(error.domain, privacy: .public) code=\(error.code)")
          if showFailure { notice = error.localizedDescription }
        }
      }
      if libraryScanID == scanID {
        if libraryScanObservation?.phase == "readComplete" { libraryScanObservation?.phase = "completed" }
        libraryScanObservation?.completedAt = Date().timeIntervalSince1970
        libraryRefreshing = false
        rebuildFocus()
        await releaseInactiveSMBShares()
        if let pending = pendingSMBPlayback {
          pendingSMBPlayback = nil
          if let item = library.first(where: { $0.id == pending.id }) { play(item, fromBeginning: pending.fromBeginning) }
          else { notice = "连接后没有找到刚才的影片，请重新扫描或选择条目" }
        }
      }
    }
  }
  func focusNavigation(at index: Int) {
    guard visibleNavigationTabs.indices.contains(index) else { return }
    let tab = visibleNavigationTabs[index]
    if activeNavigationTab != tab {
      switch tab {
      case .home: navigate(.home)
      case .library: navigate(.library)
      case .bilibili: navigate(.bilibili)
      case .quark:
        guard let plugin = plugins.first(where: { $0.id == "mtv.quark" && $0.isAvailable }) else { return }
        openModule(plugin)
      case .extensions: navigate(.extensions)
      case .settings: navigate(.settings)
      }
    }
    focus.select(row: 0, column: index)
  }
  private func moveMainFocus(dx: Int, dy: Int) {
    if section == .home, focus.row == 1, dx != 0, dy == 0 {
      stepHero(dx); return
    }
    if section == .settings, focus.row > 0 {
      moveSettingsFocus(dx: dx, dy: dy); return
    }
    if hasContextSidebar, dx < 0, dy == 0, focus.row >= mediaFocusOffset, focus.column == 0 {
      openContextSidebar()
      return
    }
    let previousRow = focus.row
    let wasNavigation = focus.row == 0
    if hasContextSidebar, wasNavigation, dy > 0, focus.rows.indices.contains(mediaFocusOffset) {
      focus.select(row: mediaFocusOffset, column: 0)
    } else if section == .extensions, wasNavigation, dy > 0, focus.rows.indices.contains(1) {
      focus.select(row: 1, column: 0)
    } else if !hasContextSidebar, (hasModuleSubnavigation || moduleIsStreamlined), wasNavigation, dy > 0,
      focus.rows.indices.contains(mediaFocusOffset) {
      focus.select(row: mediaFocusOffset, column: 0)
    } else {
      focus.move(dx: dx, dy: dy)
    }
    if focus.row == 0 {
      // Enter the tab bar on the current tab, rather than on the column of a card below it.
      focusNavigation(at: wasNavigation ? focus.column : (navigationTabIndex))
    } else if !hasContextSidebar, hasBilibiliTabs, focus.row == bilibiliChannelRow {
      if previousRow == bilibiliChannelRow {
        selectBilibiliChannel(at: focus.column)
      } else {
        // Vertical movement onto the channel bar restores focus to the active channel without wiping search or reloading.
        let activeIdx = BilibiliChannel.allCases.firstIndex(of: bilibiliChannel) ?? 2
        focus.select(row: bilibiliChannelRow, column: activeIdx)
      }
    } else if !hasContextSidebar, hasRetroArchSystemTabs, focus.row == bilibiliChannelRow {
      let index = previousRow == bilibiliChannelRow ? focus.column : (retroArchSystems.firstIndex(of: retroArchSelectedSystem) ?? 0)
      if retroArchSystems.indices.contains(index) { selectRetroArchSystem(retroArchSystems[index]) }
    }
    if section == .bilibili, moduleHasToolbarRow, dy != 0, focus.row == moduleToolbarRow, previousRow != moduleToolbarRow {
      focus.select(row: moduleToolbarRow, column: 0)
    }
    if section == .settings, previousRow == 0, focus.row > 0 {
      settingsSidebarFocus = true; focus.select(row: settingsGroup, column: 0)
    }
    if section == .bilibili, focus.row >= max(mediaFocusOffset, mediaFocusOffset + mediaRows.count - 2) {
      loadMoreModuleIfNeeded()
    }
  }
  func loadMoreModuleIfNeeded() {
    guard section == .bilibili, !foregroundLoading, moduleLoadFailure == nil, let page = moduleNextPage else { return }
    loadModule(action: search.isEmpty ? "browse" : "search", input: ["query": search, "page": page], append: true)
  }
  func selectBilibiliChannel(at index: Int, openSearchIfEmpty: Bool = false) {
    guard hasBilibiliTabs, BilibiliChannel.allCases.indices.contains(index) else { return }
    let channel = BilibiliChannel.allCases[index]
    let wasSame = channel == bilibiliChannel
    bilibiliChannel = channel
    if hasContextSidebar {
      focus.select(row: mediaFocusOffset, column: 0)
    } else {
      focus.select(row: bilibiliChannelRow, column: index)
    }
    if channel == .search {
      modulePath = []; moduleHistory = []; detail = nil
      let query = search.isEmpty ? bilibiliLastSearch : search
      if !query.isEmpty {
        let needsReload = !wasSame || online.isEmpty || search != query
        search = query
        bilibiliLastSearch = query
        if needsReload {
          loadModule(action: "search", input: ["query": query])
        }
      } else {
        loadTask?.cancel(); loading = false; moduleLoadFailure = nil; moduleNeedsLogin = false
        online = []; moduleNextPage = nil
        rebuildFocus()
        focus.select(row: hasContextSidebar ? mediaFocusOffset : bilibiliChannelRow, column: hasContextSidebar ? 0 : index)
        if openSearchIfEmpty { showKeyboard() }
      }
      return
    }
    let reload = !wasSame || !modulePath.isEmpty || !search.isEmpty
    if reload {
      modulePath = []; moduleHistory = []; search = ""; detail = nil
      loadModule()
    }
    if hasContextSidebar {
      focus.select(row: mediaFocusOffset, column: 0)
    } else {
      focus.select(row: bilibiliChannelRow, column: index)
    }
  }
  func navigate(_ value: Section) {
    contextSidebarVisible = false
    nativeMedia.close()
    mediaSessionConsent = nil
    libraryBrowser.close()
    historyOpenID = UUID(); savedContentReturn = nil; continueWatching.menuID = nil; watchlist.menuID = nil; itemActions.close()
    sourceSwitchID = UUID()
    pendingOverviewItem = nil
    libraryOverview.close()
    if value != .library { returnToOverview = false }
    if preparingPlayback { stopPlayback() }
    resumeModuleOnLoginDismiss = false
    login.close(reload: false)
    metadata.close()
    automaticMetadata.close()
    localFolders.close(); romFolders.close()
    playbackRequestID = UUID()
    if value == .bilibili {
      guard let plugin = plugins.first(where: { $0.id == "mtv.bilibili" }) else {
        notice = "哔哩哔哩插件未安装，详见设置中的插件诊断。"
        return
      }
      openModule(plugin)
      return
    }
    moduleGeneration = UUID()
    loadTask?.cancel()
    moduleLoadFailure = nil
    loading = false
    section = value
    if value == .extensions, !DocumentationPreview.isActive { loadInstalledApps() }
    if value == .settings, !CommandLine.arguments.contains("--ui-smoke") {
      bluetooth.refreshSummary(useIOBluetooth: false)
      wifi.refreshSummary()
    }
    libraryPath = []
    libraryHistory = []
    search = ""
    detail = nil
    notice = nil
    rebuildFocus(reset: true)
  }
  func openModule(_ plugin: PluginRecord, initialDetail: MediaItem? = nil) {
    contextSidebarVisible = false
    nativeMedia.close()
    if plugin.manifest.applicationLaunch != nil, initialDetail == nil {
      notice=nil
      externalApp.launch(plugin)
      if externalApp.phase == "not-installed" { notice = externalApp.message }
      return
    }
    if plugin.manifest.nativeLibraries != nil {
      do {
        if plugin.manifest.nativeLibraries?.contains(where: { ["photos","pictures"].contains($0) }) == true {
          let share = try currentValidatedSMBShare(currentSMBBoundary)
          let roots = mediaRoot.isEmpty ? FileManager.default.urls(for:.picturesDirectory,in:.userDomainMask) : [URL(fileURLWithPath:mediaRoot)]
          try NativeLibrary.shared.configure(pluginID:plugin.id,roots:roots,share:share)
        } else { try NativeLibrary.shared.configure(pluginID:plugin.id,roots:[]) }
      } catch {
        NativeLibrary.shared.markUnavailable(pluginID:plugin.id,message:L("The selected media source is unavailable. Reconnect it in Settings."))
      }
    }
    mediaSessionConsent = nil
    if let initialDetail, initialDetail.source != plugin.id || initialDetail.isFolder || initialDetail.isLibraryCollection {
      notice = "保存的内容不属于当前模块"; return
    }
    resumeModuleOnLoginDismiss = false
    login.close(reload: false)
    playbackRequestID = UUID()
    guard plugin.isAvailable else {
      notice = L("\(plugin.title) · 开发中")
      return
    }
    if plugin.id == "mtv.iptv", initialDetail == nil, !DocumentationPreview.isActive {
      launchIPTVDirectPlayback()
      return
    }
    activePlugin = plugin
    if plugin.id == "mtv.bilibili" { bilibiliChannel = .home }
    if plugin.id == "mtv.youtube" { youtubeFeed = .home }
    moduleLoadFailure = nil
    moduleNeedsLogin = false
    autoPromptedLoginKey = nil
    modulePath = []
    moduleHistory = []
    if moduleSessionAccess == .stored { login.refresh(plugin) }
    section = .bilibili
    search = ""
    online = []
    moduleNextPage = nil
    detail = nil
    notice = nil
    rebuildFocus(reset: true)
    if let initialDetail {
      moduleGeneration = UUID(); loadTask?.cancel(); loadTask = nil; loading = false
      selectContent(initialDetail)
    } else { loadModule() }
  }
  func loadModule(action: String = "browse", input: [String: String] = [:], append: Bool = false) {
    guard let plugin = activePlugin else { return }
    if DocumentationPreview.isActive {
      DocumentationPreview.applyInteractiveModule(plugin, to: self)
      return
    }
    if plugin.id == "mtv.retroarch" {
      loadRetroArch(query: action == "search" ? (input["query"] ?? search) : search)
      return
    }
    if plugin.id == "mtv.moonlight" {
      loadMoonlight()
      return
    }
    if plugin.id == "mtv.iptv" {
      loadIPTV(query: action == "search" ? (input["query"] ?? search) : search)
      return
    }
    if plugin.id == "mtv.youtube" {
      loadYouTube(query: action == "search" ? (input["query"] ?? search) : search)
      return
    }
    if plugin.id == "mtv.netease" {
      loadNetEase(query: action == "search" ? (input["query"] ?? search) : search)
      return
    }

    var input = input
    if plugin.id == "mtv.bilibili", action == "browse" { input["channel"] = bilibiliChannel.rawValue }
    if plugin.id == "mtv.quark", action == "browse" { input["sort"] = quarkSortField.serverSortKey(ascending: quarkSortAscending) }
    if let reference = modulePath.last?.reference { input["folder"] = reference }
    loadTask?.cancel()
    let generation = UUID()
    moduleGeneration = generation
    moduleLoadFailure = nil
    let path = modulePath.compactMap(\.reference)
    let query = search
    let requestedPage = input["page"]
    if !append {
      online = []
      moduleNextPage = nil
      moduleNeedsLogin = false
    }
    loading = true
    loadTask = Task {
      defer {
        if moduleGeneration == generation {
          let moveToFirst = focusFirstModuleItemOnLoad && !append
          if !append { focusFirstModuleItemOnLoad = false }
          loading = false
          rebuildFocus()
          if moduleLoadFailure != nil, focus.row > 0, !keyboardVisible, !login.isPresented, detail == nil {
            focus.select(row: mediaFocusOffset + mediaRows.count, column: 0)
          } else if moveToFirst, focus.row > 0, !visibleItems.isEmpty, !keyboardVisible, !login.isPresented, detail == nil {
            focus.select(row: mediaFocusOffset, column: 0)
          }
        }
      }
      do {
        let quarkAccount = plugin.id == "mtv.quark" && moduleSessionAccess == .stored
          ? try? await CloudPhotos.shared.quarkDirectoryAccount() : nil
        let data = try await PluginClient.execute(
          plugin, action: action, input: input, sessionAccess: moduleSessionAccess)
        guard !Task.isCancelled, moduleGeneration == generation else { return }
        let page = try JSONDecoder().decode(PluginPage.self, from: data)
        guard page.requiresLogin != true || plugin.manifest.authentication != nil else {
          throw MTVError.message("插件要求登录但未声明账号支持")
        }
        guard page.requiresLogin != true || (page.items.isEmpty && page.next == nil) else {
          throw MTVError.message("登录提示页不能同时包含内容或分页")
        }
        moduleNeedsLogin = page.requiresLogin == true
        var normalized = try PluginContentValidator.normalize(page.items, manifest: plugin.manifest)
        if plugin.id == "mtv.quark", !append, path.isEmpty, query.isEmpty {
          normalized = QuarkPinnedFoldersStore().mergeIntoRoot(normalized)
        }
        if plugin.id == "mtv.quark", normalized.contains(where: { $0.kind == .photo }) {
          let photos = try await CloudPhotos.shared.registerQuarkDirectoryPhotos(data, account: quarkAccount)
          let byID = Dictionary(photos.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
          for index in normalized.indices where normalized[index].kind == .photo {
            guard let item = byID["quark:" + normalized[index].id] else { throw MTVError.message("Invalid Quark photo reference") }
            normalized[index] = item
          }
        }
        for index in normalized.indices where normalized[index].kind == .photo || (normalized[index].reference?.hasPrefix(ApplePhotosLibrary.prefix) == true) {
          let reference = normalized[index].reference ?? ""
          if plugin.manifest.nativeLibraries?.contains("photos") == true {
            normalized[index].poster = try await PhotoResources.artwork(owner:plugin.id,reference:reference)
          } else if normalized[index].kind == .photo, reference.hasPrefix("quark:"), plugin.manifest.nativeLibraries?.contains("quark-pictures") == true {
            normalized[index].poster = await CloudPhotos.shared.preview(owner:plugin.id,reference:reference)
          } else if normalized[index].kind == .photo {
            let url = try NativeLibrary.shared.asset(pluginID:plugin.id,services:plugin.manifest.nativeLibraries ?? [],reference:reference,kind:.photo)
            normalized[index].poster = url.absoluteString
          }
        }
        for index in normalized.indices {
          if let artwork = normalized[index].artworkReference, plugin.manifest.nativeLibraries?.contains("music") == true {
            normalized[index].poster = await MusicArtwork.shared.reference(owner:plugin.id,track:artwork)
          }
        }
        guard !Task.isCancelled, moduleGeneration == generation else { return }
        let previousIDs = Set(online.map(\.id))
        if let next = page.next, next == requestedPage { throw MTVError.message("这一页没有前进，已停止重复加载，请稍后重试") }
        if action == "lookup" {
          guard page.requiresLogin != true, page.next == nil, normalized.count == 1, !normalized[0].isFolder else { throw MTVError.message("模块没有返回唯一可打开的视频") }
        }
        if page.requiresLogin == true {
          online = []
          moduleNeedsLogin = true
          let promptKey = plugin.id + ":" + (plugin.id == "mtv.bilibili" ? bilibiliChannel.rawValue : "root")
          if autoPromptedLoginKey != promptKey,
             plugin.manifest.authentication != nil,
             !DocumentationPreview.isActive,
             !CommandLine.arguments.contains("--ui-smoke"),
             !login.isPresented
          {
            autoPromptedLoginKey = promptKey
            Task { @MainActor in
              guard self.activePlugin?.id == plugin.id, !self.login.isPresented else { return }
              self.showLogin(plugin)
            }
          }
        } else if append {
          let existing = Set(online.map(\.id))
          online += normalized.filter { !existing.contains($0.id) }
        } else {
          online = normalized
        }
        moduleNextPage = page.next
        // A filtered cloud-drive page can contain only documents. Its advancing
        // cursor must survive so a later page's films are not silently omitted.
        if append, !PluginPagination.mayAdvance(returnedIDs: normalized.map(\.id), knownIDs: previousIDs) { moduleNextPage = nil }
        if action == "lookup", let item = normalized.first { selectContent(item) }
      } catch {
        guard !Task.isCancelled, moduleGeneration == generation else { return }
        moduleLoadFailure = ModuleLoadFailure(pluginID: plugin.id, action: action, input: input,
          append: append, path: path, query: query, message: String(error.localizedDescription.prefix(600)))
      }
    }
  }
  func retryModuleLoad() {
    guard let failure = moduleLoadFailure, !foregroundLoading, section == .bilibili,
      activePlugin?.id == failure.pluginID, modulePath.compactMap(\.reference) == failure.path
    else { return }
    search = failure.query
    loadModule(action: failure.action, input: failure.input, append: failure.append)
  }
  func openNativeMedia(_ item: MediaItem) {
    guard let plugin = activePlugin, plugin.id == item.source, let reference = item.reference, let kind = item.kind else { return }
    if kind == .photo, plugin.manifest.nativeLibraries?.contains("photos") == true {
      stopPlayback()
      let peers = online.filter { $0.kind == .photo }
      let idx = peers.firstIndex(where: { $0.id == item.id }) ?? 0
      if reference.hasPrefix(ApplePhotosLibrary.prefix) {
        nativeMedia.openApplePhoto(item, index: idx, total: peers.count)
      } else {
        let requestID = playbackRequestID
        nativeMedia.openRemote(item,read:{ try await PhotoResources.read(owner:plugin.id,reference:reference) },failure:{ [weak self] error in
          guard let self, self.activePlugin?.id == plugin.id, self.playbackRequestID == requestID else { return }
          if case PhotoResources.Failure.mediaApprovalRequired(let owner, let host) = error {
            self.nativeMedia.close()
            self.mediaSessionConsent = MediaSessionConsent(requestID:requestID,pluginID:owner,host:host,item:item,fromBeginning:false)
            self.mediaSessionConsentSelection = 1
          }
        })
      }
      nativeMedia.onStep = { [weak self] step in
        guard let self, let current = self.nativeMedia.item, let index = peers.firstIndex(where:{$0.id==current.id}), peers.indices.contains(index+step) else { return }
        self.openNativeMedia(peers[index+step])
      }
      return
    }
    if kind == .photo, reference.hasPrefix("quark:"), plugin.manifest.nativeLibraries?.contains("quark-pictures") == true {
      stopPlayback()
      let requestID = playbackRequestID
      nativeMedia.openRemote(item,read:{ try await CloudPhotos.shared.data(owner:plugin.id,reference:reference) },failure:{ [weak self] error in
        guard let self, self.activePlugin?.id == plugin.id, self.playbackRequestID == requestID else { return }
        if case CloudPhotoFailure.mediaApprovalRequired(let host) = error {
          self.nativeMedia.close()
          self.mediaSessionConsent = MediaSessionConsent(requestID:requestID,pluginID:"mtv.quark",host:host,item:item,fromBeginning:false)
          self.mediaSessionConsentSelection = 1
        }
      })
      let peers = online.filter { $0.kind == .photo }
      nativeMedia.onStep = { [weak self] step in
        guard let self, let current = self.nativeMedia.item, let index = peers.firstIndex(where:{$0.id==current.id}), peers.indices.contains(index+step) else { return }
        self.openNativeMedia(peers[index+step])
      }
      return
    }
    if kind == .audio, reference.hasPrefix(AppleMusicBridge.prefix) {
      let peers = online.filter { $0.kind == .audio }
      stopPlayback()
      nativeMedia.onStep = { [weak self] step in
        guard let self, let current = self.nativeMedia.item, let index = peers.firstIndex(where:{$0.id==current.id}), peers.indices.contains(index+step) else { return }
        self.openNativeMedia(peers[index+step])
      }
      nativeMedia.openAppleMusic(item)
      return
    }
    do {
      let url = try NativeLibrary.shared.asset(pluginID:plugin.id,services:plugin.manifest.nativeLibraries ?? [],reference:reference,kind:kind)
      let peers = online.filter { $0.kind == kind }
      stopPlayback()
      nativeMedia.onStep = { [weak self] step in
        guard let self, let current = self.nativeMedia.item, let index = peers.firstIndex(where:{$0.id==current.id}), peers.indices.contains(index+step) else { return }
        self.openNativeMedia(peers[index+step])
      }
      nativeMedia.open(item,url:url,access:NativeLibrary.shared.fileAccess(pluginID:plugin.id,reference:reference,url:url))
    } catch { notice = error.localizedDescription }
  }
  func activateCard(_ item: MediaItem) {
    if item.source == "mtv.retroarch" { launchRetroArchGame(item); return }
    if item.source == "mtv.moonlight" { activateMoonlightItem(item); return }
    if item.source == "mtv.iptv" { playIPTVChannel(item); return }
    if item.source == "mtv.youtube" { playYouTubeVideo(item); return }
    if item.source == "mtv.netease" { playNetEaseTrack(item); return }
    if item.kind == .photo || item.kind == .audio { openNativeMedia(item); return }
    if var episode = libraryCatalog.singlePlayableEpisode(of: item) {
      episode.title = item.title
      episode.poster = episode.poster ?? item.poster
      detail = nil
      play(episode)
      return
    }
    let isSmoke = CommandLine.arguments.contains("--ui-smoke")
    if !isSmoke, item.isLibraryCollection {
      if let target = DetailCollectionShelf.preferredEpisode(for: item, catalog: libraryCatalog, resumeStore: resumeStore) {
        detail = nil
        play(target)
        return
      }
    }
    if item.isFolder || item.isLibraryCollection { selectContent(item) }
    else { detail = nil; play(item) }
  }
  private func syncOrConfigureDetailShelf(for item: MediaItem) {
    let alreadyInShelf = detailShelf.groups.contains { group in
      group.episodes.contains { $0.id == item.id || ($0.reference != nil && $0.reference == item.reference) }
    }
    if alreadyInShelf {
      detailShelf.syncCurrentItem(item)
      return
    }
    let plugin = plugins.first { $0.id == item.source }
    let fallbackSiblings = item.source == "local" ? [] : online.filter { !$0.isFolder && $0.kind != .photo && $0.kind != .audio && $0.source == item.source }
    let fallbackTitle = item.source == "mtv.bilibili" ? bilibiliChannel.title : (modulePath.last?.title ?? moduleTitle)
    detailShelf.configure(for: item, catalog: libraryCatalog, plugin: plugin, sessionAccess: moduleSessionAccess, fallbackSiblings: fallbackSiblings, fallbackTitle: fallbackTitle)
  }
  func playFromDetailShelf(_ episode: MediaItem) {
    detail = episode
    detailAction = 0
    detailShelf.focusedRegion = .actions
    play(episode)
  }
  func selectContent(_ item: MediaItem) {
    let previousSavedReturn = savedContentReturn
    let previousSavedDetail = savedContentReturn == nil ? nil : detail
    historyOpenID = UUID(); savedContentReturn = nil
    if item.isLibraryCollection {
      guard item.source == "local", libraryCatalog.children[item.id] != nil,
        section == .library || section == .home
      else { return }
      libraryHistory.append(
        LibraryPosition(section: section, query: search, row: focus.row, column: focus.column))
      libraryPath.append(item)
      section = .library
      search = ""
      detail = nil
      rebuildFocus()
      focus.select(row: visibleItems.isEmpty ? 1 : mediaFocusOffset, column: 0)
      return
    }
    guard item.isFolder else {
      detail = item
      detailAction = 0
      return
    }
    guard section == .bilibili, let plugin = activePlugin, item.source == plugin.id,
      plugin.manifest.capabilities.contains("folders"), let reference = item.reference,
      !reference.isEmpty, modulePath.count < 64,
      !modulePath.contains(where: { $0.reference == reference })
    else {
      notice = "无法打开此目录，或目录层级过深"
      return
    }
    moduleHistory.append(
      ModuleSnapshot(
        items: online, next: moduleNextPage, query: search,
        failure: moduleLoadFailure,
        row: focus.row, column: focus.column,
        savedDetail: previousSavedDetail, savedReturn: previousSavedReturn))
    modulePath.append(item)
    search = ""
    detail = nil
    focusFirstModuleItemOnLoad = true
    focus.select(row: 1, column: 0)
    loadModule()
  }
  func canOpenCollection(_ item: MediaItem) -> Bool {
    section == .bilibili && item.source == activePlugin?.id && !item.isFolder
      && item.collectionReference != nil && activePlugin?.manifest.capabilities.contains("folders") == true
  }
  var detailHasSecondaryAction: Bool {
    guard let detail else { return false }
    return detailControls(for: detail).count > 2
  }
  enum DetailControl: Hashable { case play, restart, metadata, collection, watchlist, delete, actions, close }
  func resumeRecord(for item: MediaItem) -> PlaybackResumeRecord? {
    guard !item.isFolder, !item.isLibraryCollection else { return nil }
    return resumeStore.record(for: item.id, source: item.source)
  }
  func canDeleteDetailItem(_ item: MediaItem) -> Bool {
    if item.source == "mtv.quark" { return true }
    if item.source == "local", item.kind != .extras {
      return !deletableLocalFiles(for: item).isEmpty
    }
    return false
  }
  func deletableLocalFiles(for item: MediaItem) -> [MediaItem] {
    guard item.source == "local", item.kind != .extras else { return [] }
    let leaves = libraryCatalog.playableFiles(of: item)
    return leaves.filter { leaf in
      guard let raw = leaf.url, let url = URL(string: raw), url.isFileURL,
        leaf.localMetadata?.sourceReachable != false else { return false }
      return FileManager.default.fileExists(atPath: url.path)
    }
  }
  func detailControls(for item: MediaItem) -> [DetailControl] {
    var controls: [DetailControl] = [.play]
    if (resumeRecord(for: item)?.resumablePosition ?? 0) > 0 { controls.append(.restart) }
    if item.source == "local" { controls.append(.metadata) }
    else if canOpenCollection(item) { controls.append(.collection) }
    if canWatchlist(item) { controls.append(.watchlist) }
    if canDeleteDetailItem(item) { controls.append(.delete) }
    if !itemActionOptions(for: item).isEmpty { controls.append(.actions) }
    return controls + [.close]
  }
  func performDetailControl(_ control: DetailControl, item: MediaItem) {
    switch control {
    case .play: play(item)
    case .restart: play(item, fromBeginning: true)
    case .metadata: presentMetadata(for: item)
    case .collection:
      if detailShelf.hasShelfItems && !CommandLine.arguments.contains("--ui-smoke") {
        detailShelf.focusedRegion = .episodes
      } else {
        openCollection(item)
      }
    case .watchlist: toggleWatchlist(item)
    case .delete:
      if let opt = itemActionOptions(for: item).first(where: { $0.isDestructive }) {
        presentItemActions(for: item, triggering: opt)
      }
    case .actions: presentItemActions(for: item)
    case .close: closeHistoryDetail()
    }
  }
  func showToast(_ message: String) {
    toastTask?.cancel()
    toastMessage = message
    toastTask = Task {
      try? await Task.sleep(nanoseconds: 2_600_000_000)
      guard !Task.isCancelled else { return }
      if toastMessage == message { toastMessage = nil }
    }
  }
  func focusedGridMediaItem() -> MediaItem? {
    guard section == .home || section == .library || section == .bilibili else { return nil }
    return mediaItem(atRow: focus.row, column: focus.column)
  }
  func itemActionOptions(for item: MediaItem) -> [ItemActionOption] {
    if item.source == "mtv.retroarch" {
      return [
        ItemActionOption(id: "ra-launch", title: L("启动游戏（全屏）"), subtitle: L("通过 RetroArch 直接启动，退出自动返回 MacTV"), symbol: "play.fill", kind: .launchRetroArchGame),
        ItemActionOption(id: "ra-ui", title: L("打开 RetroArch 主界面"), subtitle: L("下载/管理核心（PPSSPP 等）与手柄设置"), symbol: "arcade.stick.console", kind: .openRetroArchUI),
        ItemActionOption(id: "ra-reveal", title: L("在访达中显示 ROM"), symbol: "folder", kind: .revealInFinder)
      ]
    }
    let target = libraryCatalog.singlePlayableEpisode(of: item) ?? item
    var options: [ItemActionOption] = []
    let cwID = continueWatching.entries.first(where: {
      $0.context.mediaID == target.id && $0.context.sourceID == target.source
    })?.id
    let hasResume = (resumeRecord(for: target)?.resumablePosition ?? 0) > 0

    if item.source == "mtv.bilibili" && !item.isFolder {
      let inWatchLater = section == .bilibili && activePlugin?.id == "mtv.bilibili"
        && bilibiliChannel == .watchLater && modulePath.isEmpty
      if inWatchLater {
        options.append(ItemActionOption(
          id: "bili-wl-remove", title: L("从稍后再看移除"),
          symbol: "clock.badge.xmark", kind: .bilibiliWatchLaterRemove))
      } else {
        options.append(ItemActionOption(
          id: "bili-wl-add", title: L("加入稍后再看"),
          symbol: "clock.badge.plus", kind: .bilibiliWatchLaterAdd))
      }
      options.append(ItemActionOption(
        id: "bili-favorites", title: L("加入 / 管理收藏夹"),
        subtitle: L("选择要加入或移出的哔哩哔哩收藏夹"),
        symbol: "star.square.on.square", kind: .bilibiliFavorites))
      if canOpenCollection(item) {
        options.append(ItemActionOption(
          id: "bili-collection", title: L("查看分 P 选集"),
          symbol: "list.bullet.rectangle", kind: .openCollection))
      }
    }

    if item.source == "mtv.quark", !item.isFolder, item.kind != .photo {
      options.append(ItemActionOption(
        id: "quark-original", title: L("以原画播放"),
        subtitle: L("使用原文件流，保留内嵌音轨与字幕"),
        symbol: "sparkles.tv", kind: .playOriginal))
    }

    if canWatchlist(target) {
      let saved = watchlist.contains(target)
      options.append(ItemActionOption(
        id: "watchlist", title: saved ? L("移出待看片单") : L("加入待看片单"),
        symbol: saved ? "bookmark.slash" : "bookmark.fill",
        kind: .toggleWatchlist(inWatchlist: saved)))
    }
    if let cwID {
      options.append(ItemActionOption(
        id: "cw-remove", title: L("移出继续观看"),
        symbol: "minus.circle", kind: .removeContinueWatching(entryID: cwID)))
    }
    if hasResume {
      options.append(ItemActionOption(
        id: "clear-resume", title: L("清除观看进度"),
        symbol: "arrow.counterclockwise", kind: .clearResume))
      options.append(ItemActionOption(
        id: "mark-watched", title: L("标记为已看完"),
        subtitle: L("清除播放进度并从继续观看移除"),
        symbol: "checkmark.circle", kind: .markWatched(continueWatchingID: cwID)))
    }

    if item.source == "local" {
      if item.kind != .extras {
        options.append(ItemActionOption(
          id: "metadata", title: L("匹配海报与资料"),
          symbol: "wand.and.stars", kind: .matchMetadata))
      }
      let deletable = deletableLocalFiles(for: item)
      if !deletable.isEmpty {
        let subtitle = deletable.count > 1
          ? L("将删除此条目下的 \(deletable.count) 个视频文件（NAS 文件将直接删除）")
          : L("移至系统废纸篓（NAS 共享文件将直接删除）")
        options.append(ItemActionOption(
          id: "local-trash", title: deletable.count > 1 ? L("删除全部 \(deletable.count) 个视频…") : L("删除影片…"),
          subtitle: subtitle,
          symbol: "trash", isDestructive: true, kind: .localTrash))
      }
    }

    if item.source == "mtv.quark" {
      if item.isFolder, let ref = item.reference, !ref.isEmpty {
        let pinned = QuarkPinnedFoldersStore().isPinned(reference: ref)
        options.insert(ItemActionOption(
          id: "quark-pin",
          title: pinned ? L("取消置顶") : L("置顶到夸克首页"),
          subtitle: pinned ? L("从夸克首页置顶区移除") : L("固定到夸克网盘根目录第一排，随时一键直达"),
          symbol: pinned ? "pin.slash" : "pin.fill",
          kind: .quarkTogglePin
        ), at: 0)
      }
      options.append(ItemActionOption(
        id: "quark-delete", title: L("移入夸克回收站…"),
        subtitle: L("删除到夸克网盘回收站，可随时恢复"),
        symbol: "trash", isDestructive: true, kind: .quarkDelete))
    }

    return options
  }
  func presentItemActions(for item: MediaItem, triggering initialOption: ItemActionOption? = nil) {
    let options = itemActionOptions(for: item)
    guard !options.isEmpty else { return }
    itemActions.present(
      item: item,
      options: options,
      execute: { [weak self] item, option in self?.executeItemAction(option, for: item) },
      toggleFavorite: { [weak self] item, folder in self?.toggleBilibiliFavorite(item: item, folder: folder) }
    )
    if let initialOption, let index = options.firstIndex(where: { $0.id == initialOption.id }) {
      itemActions.selection = index
      itemActions.activate()
    }
  }
  func executeItemAction(_ option: ItemActionOption, for item: MediaItem) {
    let target = libraryCatalog.singlePlayableEpisode(of: item) ?? item
    switch option.kind {
    case .playOriginal:
      itemActions.close()
      play(item, preferOriginal: true)
    case .toggleWatchlist(let inWatchlist):
      toggleWatchlist(target)
      itemActions.close()
      showToast(inWatchlist ? L("已移出待看片单") : L("已加入待看片单"))
    case .removeContinueWatching(let entryID):
      try? resumeStore.forgetHistory(entryID)
      continueWatching.reload()
      itemActions.close()
      showToast(L("已移出继续观看"))
    case .clearResume:
      resumeStore.clear(for: target.id, source: target.source)
      continueWatching.reload()
      rootBrowseCache = nil
      itemActions.close()
      showToast(L("已清除观看进度"))
    case .markWatched(let cwID):
      resumeStore.clear(for: target.id, source: target.source)
      if let cwID { try? resumeStore.forgetHistory(cwID) }
      continueWatching.reload()
      rootBrowseCache = nil
      itemActions.close()
      showToast(L("已标记为已看完"))
    case .matchMetadata:
      itemActions.close()
      presentMetadata(for: item)
    case .openCollection:
      itemActions.close()
      openCollection(item)
    case .bilibiliWatchLaterAdd:
      runPluginManage(pluginID: "mtv.bilibili", input: [
        "operation": "watchLaterAdd", "reference": item.reference ?? item.id
      ]) { [weak self] message in
        self?.itemActions.close()
        self?.showToast(message ?? L("已加入稍后再看"))
      }
    case .bilibiliWatchLaterRemove:
      runPluginManage(pluginID: "mtv.bilibili", input: [
        "operation": "watchLaterRemove", "reference": item.reference ?? item.id
      ]) { [weak self] message in
        guard let self else { return }
        if self.section == .bilibili, self.activePlugin?.id == "mtv.bilibili",
          self.bilibiliChannel == .watchLater, self.modulePath.isEmpty {
          self.removeOnlineItem(id: item.id)
        }
        self.itemActions.close()
        self.showToast(message ?? L("已从稍后再看移除"))
      }
    case .bilibiliFavorites:
      loadBilibiliFavoriteFolders(for: item)
    case .quarkTogglePin:
      guard let ref = item.reference, !ref.isEmpty else { itemActions.close(); return }
      let pinned = QuarkPinnedFoldersStore().toggle(reference: ref, title: item.title)
      itemActions.close()
      if section == .bilibili, activePlugin?.id == "mtv.quark", modulePath.isEmpty, search.isEmpty {
        loadModule()
      }
      showToast(pinned ? L("已置顶到夸克首页") : L("已取消置顶"))
    case .quarkDelete:
      runPluginManage(pluginID: "mtv.quark", input: [
        "operation": "delete", "reference": item.reference ?? item.id
      ]) { [weak self] message in
        guard let self else { return }
        self.removeOnlineItem(id: item.id)
        self.forgetSavedEntries(mediaID: item.id, sourceID: "mtv.quark")
        self.itemActions.close()
        self.showToast(message ?? L("已移入夸克回收站"))
      }
    case .localTrash:
      trashLocalItem(item, target: target)
    case .launchRetroArchGame:
      itemActions.close()
      launchRetroArchGame(item)
    case .openRetroArchUI:
      itemActions.close()
      openRetroArchApp()
    case .launchInstalledApp(let path, let bundleID, let name):
      itemActions.close()
      externalApp.launchStandaloneApp(at: URL(fileURLWithPath: path), bundleID: bundleID, title: name)
    case .revealInFinder:
      itemActions.close()
      if let path = retroArchROMPath(for: item) ?? item.reference {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
      }
    }
  }
  private struct PluginManageResponse: Decodable {
    let ok: Bool?
    let removedFromList: Bool?
    let message: String?
  }
  private struct BilibiliFoldersResponse: Decodable {
    let folders: [BilibiliFavoriteFolder]
  }
  private func runPluginManage(
    pluginID: String, input: [String: String], onSuccess: @escaping @MainActor (String?) -> Void
  ) {
    guard let plugin = plugins.first(where: { $0.id == pluginID }) else {
      if itemActions.isPresented { itemActions.setBusy(false, error: L("未找到对应模块")) }
      else { notice = L("未找到对应模块") }
      return
    }
    if itemActions.isPresented { itemActions.setBusy(true) }
    Task {
      do {
        let data = try await PluginClient.execute(plugin, action: "manage", input: input, sessionAccess: moduleSessionAccess)
        let response = try? JSONDecoder().decode(PluginManageResponse.self, from: data)
        onSuccess(response?.message)
      } catch {
        if itemActions.isPresented { itemActions.setBusy(false, error: error.localizedDescription) }
        else { notice = error.localizedDescription }
      }
    }
  }
  private func loadBilibiliFavoriteFolders(for item: MediaItem) {
    guard let plugin = plugins.first(where: { $0.id == "mtv.bilibili" }) else {
      itemActions.setBusy(false, error: L("未找到哔哩哔哩模块"))
      return
    }
    itemActions.setBusy(true)
    Task {
      do {
        let data = try await PluginClient.execute(
          plugin, action: "manage",
          input: ["operation": "favoriteFolders", "reference": item.reference ?? item.id],
          sessionAccess: moduleSessionAccess)
        let response = try JSONDecoder().decode(BilibiliFoldersResponse.self, from: data)
        itemActions.showBilibiliFolders(response.folders)
      } catch {
        itemActions.setBusy(false, error: error.localizedDescription)
      }
    }
  }
  private func toggleBilibiliFavorite(item: MediaItem, folder: BilibiliFavoriteFolder) {
    let mode = folder.contains ? "remove" : "add"
    runPluginManage(pluginID: "mtv.bilibili", input: [
      "operation": "favoriteDeal",
      "reference": item.reference ?? item.id,
      "folderID": folder.id,
      "mode": mode
    ]) { [weak self] _ in
      guard let self else { return }
      let nowContains = !folder.contains
      self.itemActions.updateFavoriteState(folderID: folder.id, contains: nowContains)
      if !nowContains, self.section == .bilibili, self.activePlugin?.id == "mtv.bilibili",
        self.modulePath.last?.reference == "fav:\(folder.id)" {
        self.removeOnlineItem(id: item.id)
      }
      self.showToast(nowContains ? L("已加入「\(folder.title)」") : L("已移出「\(folder.title)」"))
    }
  }
  private func removeOnlineItem(id: String) {
    online.removeAll { $0.id == id }
    if detail?.id == id { detail = nil }
    rebuildFocus()
  }
  private func forgetSavedEntries(mediaID: String, sourceID: String) {
    for entry in continueWatching.entries where entry.context.mediaID == mediaID && entry.context.sourceID == sourceID {
      try? resumeStore.forgetHistory(entry.id)
    }
    for entry in watchlist.entries where entry.mediaID == mediaID && entry.sourceID == sourceID {
      try? resumeStore.removeFromWatchlist(entry.id)
    }
    continueWatching.reload()
    watchlist.reload()
  }
  private func trashLocalItem(_ item: MediaItem, target: MediaItem) {
    let files = deletableLocalFiles(for: item)
    guard !files.isEmpty else {
      itemActions.setBusy(false, error: L("无法定位要删除的影片文件"))
      return
    }
    var deletedIDs = Set<String>()
    var removedDirectly = false
    var lastError: Error?
    for file in files {
      guard let raw = file.url, let url = URL(string: raw), url.isFileURL else { continue }
      do {
        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        deletedIDs.insert(file.id)
      } catch {
        // SMB / NAS volumes on macOS do not provide a Trash directory; fall back to direct removal after explicit confirmation.
        do {
          try FileManager.default.removeItem(at: url)
          deletedIDs.insert(file.id)
          removedDirectly = true
        } catch let removeError {
          lastError = removeError
        }
      }
    }
    if deletedIDs.isEmpty {
      itemActions.setBusy(false, error: L("删除失败：") + (lastError?.localizedDescription ?? L("权限不足或片源不可写")))
      return
    }
    rawLibrary.removeAll { deletedIDs.contains($0.id) }
    library.removeAll { deletedIDs.contains($0.id) }
    for id in deletedIDs {
      resumeStore.clear(for: id, source: "local")
      forgetSavedEntries(mediaID: id, sourceID: "local")
    }
    let oldPathIDs = libraryPath.map(\.id)
    libraryCatalog = LibraryCatalog.build(library)
    libraryPath = libraryCatalog.restoringDisplayedPath(oldPathIDs)
    rootBrowseCache = nil
    if let d = detail, deletedIDs.contains(d.id) || d.id == item.id { detail = nil }
    rebuildFocus()
    itemActions.close()
    if deletedIDs.count > 1 {
      showToast(L("已删除 \(deletedIDs.count) 个视频文件"))
    } else {
      showToast(removedDirectly ? L("已删除影片") : L("已移至废纸篓"))
    }
  }
  func loadInstalledApps() {
    Task {
      let apps = await Task.detached(priority: .userInitiated) {
        InstalledAppsCatalog.discover(includeSystemApps: true)
      }.value
      installedApps = apps
      if section == .extensions { rebuildFocus() }
    }
  }
  private func startInstalledAppsWatchers() {
    guard !CommandLine.arguments.contains("--ui-smoke"), appFolderWatchers.isEmpty else { return }
    let homeApps = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path
    for dirPath in ["/Applications", homeApps] {
      let fd = open(dirPath, O_EVTONLY)
      guard fd >= 0 else { continue }
      let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
      source.setEventHandler { [weak self] in
        guard let self else { return }
        self.appFolderRefreshTask?.cancel()
        self.appFolderRefreshTask = Task { @MainActor [weak self] in
          try? await Task.sleep(for: .milliseconds(450))
          guard !Task.isCancelled else { return }
          self?.loadInstalledApps()
        }
      }
      source.setCancelHandler { close(fd) }
      source.resume()
      appFolderWatchers.append(source)
    }
    appsDidBecomeActiveObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
    ) { [weak self] _ in
      Task { @MainActor [weak self] in
        guard let self, self.section == .extensions else { return }
        self.loadInstalledApps()
      }
    }
  }
  func setDocumentationInstalledApps(_ apps: [InstalledMacApp]) {
    installedApps = apps
    if section == .extensions { rebuildFocus() }
  }
  func setDocumentationRetroArch(snapshot: RetroArchLibrarySnapshot) {
    retroArchSnapshot = snapshot
    retroArchSelectedSystem = ""
    online = snapshot.games.map { $0.toMediaItem() }
    if section == .bilibili { rebuildFocus() }
  }
  func launchInstalledApp(_ app: InstalledMacApp) {
    externalApp.launchStandaloneApp(
      at: URL(fileURLWithPath: app.path),
      bundleID: app.bundleID,
      title: app.name,
      pluginID: "mtv.apps")
  }
  func presentInstalledAppActions(_ app: InstalledMacApp) {
    let placeholder = MediaItem(
      id: app.id,
      title: app.name,
      subtitle: app.category.isEmpty ? (app.isSystemApp ? L("系统应用") : L("本机应用")) : app.category,
      overview: app.path,
      source: "mtv.apps",
      reference: app.path)
    let options = [
      ItemActionOption(
        id: "app-open", title: L("打开应用"),
        subtitle: L("退出应用后自动返回 MacTV"),
        symbol: "play.fill",
        kind: .launchInstalledApp(path: app.path, bundleID: app.bundleID, name: app.name)),
      ItemActionOption(
        id: "app-reveal", title: L("在访达中显示"),
        symbol: "folder",
        kind: .revealInFinder)
    ]
    itemActions.present(
      item: placeholder,
      options: options,
      execute: { [weak self] item, option in self?.executeItemAction(option, for: item) },
      toggleFavorite: { _, _ in })
  }
  func loadRetroArch(query: String = "") {
    loadTask?.cancel()
    moduleLoadFailure = nil
    moduleNeedsLogin = false
    moduleNextPage = nil
    loading = true
    let customFolders = CommandLine.arguments.contains("--ui-smoke") ? [] : RetroArchCatalog.loadCustomROMFolders()
    let generation = UUID()
    moduleGeneration = generation
    loadTask = Task {
      let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: RetroArchCatalog.bundleID)
      let snapshot = await Task.detached(priority: .userInitiated) {
        RetroArchCatalog.discover(appURL: appURL, customROMFolders: customFolders)
      }.value
      guard !Task.isCancelled, moduleGeneration == generation else { return }
      retroArchSnapshot = snapshot
      if !retroArchSelectedSystem.isEmpty, !snapshot.systems.contains(retroArchSelectedSystem) {
        retroArchSelectedSystem = ""
      }
      applyRetroArchFilter(query: query)
      loading = false
      rebuildFocus()
    }
  }
  func selectRetroArchSystem(_ system: String) {
    retroArchSelectedSystem = system
    applyRetroArchFilter(query: search)
    rebuildFocus()
  }
  private func applyRetroArchFilter(query: String) {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    let filteredGames = retroArchSnapshot.games.filter { game in
      let matchesSystem = retroArchSelectedSystem.isEmpty || game.system == retroArchSelectedSystem
      let matchesQuery = trimmed.isEmpty
        || game.title.localizedCaseInsensitiveContains(trimmed)
        || game.system.localizedCaseInsensitiveContains(trimmed)
        || game.coreName.localizedCaseInsensitiveContains(trimmed)
      return matchesSystem && matchesQuery
    }
    online = filteredGames.map { $0.toMediaItem() }
  }
  func retroArchROMPath(for item: MediaItem) -> String? {
    retroArchSnapshot.games.first(where: { $0.id == item.id })?.romPath
  }
  func launchRetroArchGame(_ item: MediaItem) {
    guard let appURL = retroArchSnapshot.appURL
      ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: RetroArchCatalog.bundleID)
      ?? RetroArchCatalog.discoverApp()
    else {
      notice = L("本机尚未安装 RetroArch。可前往 retroarch.com 下载或执行 brew install --cask retroarch-metal 安装后再启动。")
      return
    }
    guard let game = retroArchSnapshot.games.first(where: { $0.id == item.id }) else {
      openRetroArchApp()
      return
    }
    let args = RetroArchCatalog.launchArguments(for: game, cores: retroArchSnapshot.cores, fullscreen: true)
    if args.count < 4 {
      notice = L("尚未找到匹配 \(game.system) 的 RetroArch 核心，将为你打开 RetroArch 主界面（可在「在线更新器 → 核心下载器」安装 PPSSPP / mGBA 等核心）。")
      externalApp.launchStandaloneApp(
        at: appURL, bundleID: RetroArchCatalog.bundleID, title: "RetroArch",
        arguments: ["-f"], pluginID: "mtv.retroarch")
      return
    }
    externalApp.launchStandaloneApp(
      at: appURL, bundleID: RetroArchCatalog.bundleID, title: game.title,
      arguments: args, pluginID: "mtv.retroarch")
  }
  func openRetroArchApp() {
    guard let appURL = retroArchSnapshot.appURL
      ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: RetroArchCatalog.bundleID)
      ?? RetroArchCatalog.discoverApp()
    else {
      notice = L("本机尚未安装 RetroArch。可前往 retroarch.com 下载（macOS Metal 版）或执行 brew install --cask retroarch-metal，安装后即可在 RetroArch 中下载 PSP（PPSSPP）等核心。")
      return
    }
    externalApp.launchStandaloneApp(
      at: appURL, bundleID: RetroArchCatalog.bundleID, title: "RetroArch",
      arguments: ["-f"], pluginID: "mtv.retroarch")
  }
  func presentRetroArchROMFolderPicker() {
    let start = RetroArchCatalog.loadCustomROMFolders().last.map { URL(fileURLWithPath: $0, isDirectory: true) }
      ?? FileManager.default.homeDirectoryForCurrentUser
    romFolders.present(at: start)
  }
  func addRetroArchROMFolder(_ directory: URL) {
    RetroArchCatalog.addCustomROMFolder(directory.path)
    romFolders.close()
    showToast(L("已添加 ROM 目录：") + directory.lastPathComponent)
    if isRetroArchModule { loadRetroArch(query: search) }
  }
  private func chooseRetroArchROMFolderUsingSystemPanel() {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = false
    panel.prompt = L("选择目录")
    panel.message = L("选择存放复古游戏 ROM 的文件夹（支持 PSP / PS1 / GBA / SNES / N64 / NDS 等）")
    if panel.runModal() == .OK, let url = panel.url {
      addRetroArchROMFolder(url)
    }
  }

  func openCollection(_ item: MediaItem) {
    guard canOpenCollection(item), let reference = item.collectionReference else { return }
    playbackRequestID = UUID()
    var collection = item
    collection.id = "mtv:parts:" + item.id
    collection.reference = reference
    collection.collectionReference = nil
    collection.kind = .folder
    selectContent(collection)
  }
  func applyLibraryItems(_ items: [MediaItem], preservingPosition: Bool = false) {
    let path = preservingPosition ? libraryPath.map(\.id) : []
    let history = libraryHistory
    let opened = preservingPosition && detail?.source == "local" ? detail?.id : nil
    let offset = mediaFocusOffset
    let position = (focus.row - offset) * gridColumns + focus.column
    let selected = preservingPosition && (section == .home || section == .library)
      && focus.row >= offset && visibleItems.indices.contains(position)
      ? visibleItems[position].id : nil
    rawLibrary = items
    do {
      metadataRecords = try metadataStore.load()
      metadataCacheError = nil
    } catch {
      metadataCacheError = error.localizedDescription
      metadataRecords = [:]
      notice = "MacTV 匹配缓存未能读取，当前显示原始信息：\(error.localizedDescription)"
    }
    if MetadataStore.prefersChinese, !localizedSeriesLoaded {
      localizedSeriesLoaded = true
      localizedSeries = (try? metadataStore.loadLocalizedSeries()) ?? [:]
    }
    library = MetadataStore.apply(metadataRecords, to: items, localizedSeries: localizedSeries)
    loadLocalizedSeries()
    libraryCatalog = LibraryCatalog.build(library)
    rootBrowseCache = nil
    libraryPath = []
    libraryHistory = []
    if preservingPosition {
      libraryPath = libraryCatalog.restoringDisplayedPath(path)
      libraryHistory = Array(history.prefix(libraryPath.count))
      if let opened { detail = library.first { $0.id == opened } }
    }
    rebuildFocus()
    if let selected, let index = visibleItems.firstIndex(where: { $0.id == selected }) {
      focus.select(row: offset + index / gridColumns, column: index % gridColumns)
    }
    if playbackPresented { refreshNextEpisodePlan() }
    if let pending = pendingOverviewItem, pending.generation == sourceSwitchID {
      let selectedSource = currentSMBProfile.map { LibrarySourceSelection(smbProfileID: $0.id) }
        ?? LibrarySourceSelection(path: mediaRoot)
      if selectedSource == pending.selection,
        let item = (libraryCatalog.root + library).first(where: { $0.id == pending.id }) {
        pendingOverviewItem = nil
        if let destination = pending.returnTo, !hasSavedContent(destination.id, shelf: destination.shelf) { return }
        selectContent(item)
        savedContentReturn = pending.returnTo
      }
    }
  }
  private func loadLocalizedSeries() {
    guard MetadataStore.prefersChinese, metadata.tokenConfigured, seriesLocalizationTask == nil,
      !CommandLine.arguments.contains("--ui-smoke") else { return }
    let identifiers = Set(library.compactMap { item -> Int? in
      guard let info = item.localMetadata, info.episode != nil,
        let attribution = item.metadataAttribution, attribution.hasPrefix("https://www.tvmaze.com/shows/"),
        let showID = Int(attribution.split(separator: "/").last ?? "") else { return nil }
      let needsText = !MetadataStore.containsChinese(info.seriesTitle ?? "") || !MetadataStore.containsChinese(info.seriesOverview ?? "")
      let needsPoster = localizedSeries[showID]?.poster == nil
      return (needsText || needsPoster) ? showID : nil
    })
    let pending = identifiers.sorted().filter { id in
      (localizedSeries[id] == nil || localizedSeries[id]?.poster == nil)
        && Date().timeIntervalSince(seriesLocalizationAttempts[id] ?? .distantPast) > 900
    }
    guard !pending.isEmpty else { return }
    let configuredToken = metadata.tmdbToken
    let tokenStore = metadata.tokenStore
    seriesLocalizationTask = Task { [weak self] in
      guard let self else { return }
      defer { self.seriesLocalizationTask = nil }
      guard let token = configuredToken ?? (try? tokenStore.load()) else { return }
      let client = MetadataClient()
      var changed = false
      for id in pending {
        guard !Task.isCancelled else { return }
        self.seriesLocalizationAttempts[id] = Date()
        if let result = try? await client.localizedSeries(tvmazeID: id, token: token) {
          self.localizedSeries[id] = result
          changed = true
        }
      }
      if changed {
        let store = self.metadataStore, records = self.localizedSeries
        do { try await Task.detached(priority: .utility) { try store.saveLocalizedSeries(records) }.value }
        catch { launchLog.error("Localized series cache could not be saved") }
        self.applyLibraryItems(self.rawLibrary, preservingPosition: true)
      }
    }
  }
  func applyMetadata(item: MediaItem, candidate: MetadataCandidate?) throws {
    guard item.source == "local", item.kind != .season,
      item.localMetadata?.episode == nil || item.kind == .series
    else { throw MTVError.message("请为影片或整个系列匹配信息") }
    if let candidate, candidate.kind != (item.kind == .series ? .series : .movie) {
      throw MTVError.message("元数据类型与所选影片不一致")
    }
    let path = libraryPath.map(\.id)
    let history = libraryHistory
    let opened = detail?.id
    metadataRecords = try metadataStore.set(targetID: item.id, candidate: candidate)
    let source = rawLibrary
    applyLibraryItems(source)
    libraryHistory = history
    libraryPath = libraryCatalog.restoringDisplayedPath(path)
    if let opened { detail = library.first { $0.id == opened } }
    rebuildFocus()
  }
  func presentMetadata(for item: MediaItem) {
    if item.kind == .versions, let first = libraryCatalog.children[item.id]?.first { presentMetadata(for: first); return }
    if item.kind == .extras { notice = "请先选择要匹配资料的影片。"; return }
    if let identity = LibraryCatalog.seriesIdentity(item),
      let series = libraryCatalog.root.first(where: { $0.id == "mtv:series:" + identity })
    {
      metadata.present(series)
    } else {
      metadata.present(item)
    }
  }
  func prepareAutomaticMetadata() {
    metadata.close()
    do {
      let matches = try metadataStore.load()
      automaticMetadata.prepare(
        targets: AutomaticMetadata.targets(files: rawLibrary, matches: matches),
        client: metadata.client, tokenStore: metadata.tokenStore, token: metadata.tmdbToken,
        inventory: LibraryInventoryReport(root: URL(fileURLWithPath: mediaRoot), basis: "app-live-catalog", files: rawLibrary, matches: matches))
    } catch { notice = error.localizedDescription }
  }
  func showMetadataToken() {
    savedKeyboardMode = (chinese, uppercase)
    textEntryTarget = .metadataToken
    keyboardDraft = ""
    keyboardSymbols = false
    clearPinyin()
    chinese = false
    uppercase = false
    keyboardFocus = FocusGrid(rows: keyboardRows.map(\.count))
    keyboardVisible = true
  }
  func pasteKeyboardText() {
    guard keyboardVisible, let value = NSPasteboard.general.string(forType: .string),
      value.utf8.count <= 4096
    else { return }
    finishComposition()
    inputText += value
  }
  func showMetadataQuery() {
    savedKeyboardMode = (chinese, uppercase)
    textEntryTarget = .metadataQuery
    keyboardDraft = metadata.query
    keyboardSymbols = false
    clearPinyin()
    uppercase = false
    keyboardFocus = FocusGrid(rows: keyboardRows.map(\.count))
    keyboardVisible = true
  }
  func showOverviewKeyboard() {
    overviewOpenID = UUID()
    savedKeyboardMode = (chinese, uppercase)
    textEntryTarget = .overviewSearch
    keyboardDraft = libraryOverview.query
    keyboardSymbols = false
    clearPinyin(); uppercase = false
    keyboardFocus = FocusGrid(rows: keyboardRows.map(\.count))
    keyboardVisible = true
  }
  func showPluginPath() {
    savedKeyboardMode = (chinese, uppercase); textEntryTarget = .pluginPath
    keyboardDraft = pluginFolders.directory?.path ?? pluginFolders.shortcutURL.path
    keyboardSymbols = false; clearPinyin(); chinese = false; uppercase = false
    keyboardFocus = FocusGrid(rows: keyboardRows.map(\.count)); keyboardVisible = true
  }
  func showPluginSourceInput(reference: Bool) {
    savedKeyboardMode=(chinese,uppercase); textEntryTarget=reference ? .pluginSourceReference:.pluginSourceURL
    keyboardDraft=reference ? (pluginManager.selectedSource?.reference ?? "main") : ""; keyboardSymbols=false; clearPinyin(); chinese=false; uppercase=false
    keyboardFocus=FocusGrid(rows:keyboardRows.map(\.count)); keyboardVisible=true
  }
  func showModuleLookup() {
    guard section == .bilibili, let plugin = activePlugin, moduleSupportsLookup else { return }
    historyOpenID = UUID(); savedContentReturn = nil
    savedKeyboardMode = (chinese, uppercase); textEntryTarget = .moduleReference
    moduleLookupOwner = plugin.id; keyboardDraft = ""; keyboardSymbols = false
    clearPinyin(); chinese = false; uppercase = true
    keyboardFocus = FocusGrid(rows: keyboardRows.map(\.count)); keyboardVisible = true
  }
  func lookupModule(_ reference: String, owner: String) {
    guard section == .bilibili, activePlugin?.id == owner, moduleSupportsLookup else { return }
    modulePath = []; moduleHistory = []; search = ""; detail = nil
    loadModule(action: "lookup", input: ["reference": reference])
  }
  func searchLibraryOverview(_ query: String) {
    libraryOverview.setQuery(query)
    presentLibraryOverview()
  }
  @discardableResult func backLibraryCollection() -> Bool {
    guard section == .library, let parent = libraryHistory.popLast() else { return false }
    libraryPath.removeLast()
    section = parent.section
    search = parent.query
    detail = nil
    rebuildFocus()
    focus.select(row: parent.row, column: parent.column)
    return true
  }
  @discardableResult func backModuleFolder() -> Bool {
    guard section == .bilibili, let parent = moduleHistory.popLast() else { return false }
    loadTask?.cancel()
    moduleGeneration = UUID()
    playbackRequestID = UUID()
    modulePath.removeLast()
    online = parent.items
    moduleNeedsLogin = false
    moduleNextPage = parent.next
    moduleLoadFailure = parent.failure
    search = parent.query
    detail = nil
    loading = false
    rebuildFocus()
    focus.select(row: parent.row, column: parent.column)
    if let savedDetail = parent.savedDetail, let destination = parent.savedReturn {
      if hasSavedContent(destination.id, shelf: destination.shelf) {
        detail = savedDetail; savedContentReturn = destination
        detailAction = detailControls(for: savedDetail).firstIndex(of: .collection) ?? 0
      } else { navigate(.home) }
    }
    return true
  }
  func showKeyboard() {
    historyOpenID = UUID(); savedContentReturn = nil
    if preparingPlayback { stopPlayback() }
    keyboardSymbols = false
    if let savedKeyboardMode { (chinese, uppercase) = savedKeyboardMode }
    savedKeyboardMode = nil
    smb.close()
    textEntryTarget = .search
    keyboardDraft = ""
    login.close(reload: false)
    playbackRequestID = UUID()
    if detail != nil {
      detail = nil
      loading = false
    }
    clearPinyin()
    candidateIndex = 0
    candidateFocus = false
    keyboardFocus = FocusGrid(rows: keyboardRows.map(\.count))
    keyboardVisible = true
  }
  func showWiFiPasswordEntry(ssid: String) {
    savedKeyboardMode = (chinese, uppercase)
    pendingWiFiSSID = ssid
    textEntryTarget = .wifiPassword
    keyboardDraft = ""
    keyboardSymbols = false
    clearPinyin()
    chinese = false
    uppercase = false
    keyboardFocus = FocusGrid(rows: keyboardRows.map(\.count))
    keyboardVisible = true
  }
  func showSMBTextEntry(_ field: SMBControl) {
    keyboardSymbols = false
    savedKeyboardMode = (chinese, uppercase)
    switch field {
    case .address:
      textEntryTarget = .smbAddress
      keyboardDraft = smb.address
    case .username:
      textEntryTarget = .smbUsername
      keyboardDraft = smb.username
    case .password:
      textEntryTarget = .smbPassword
      keyboardDraft = smb.password
    default: return
    }
    clearPinyin()
    chinese = false
    uppercase = false
    keyboardFocus = FocusGrid(rows: keyboardRows.map(\.count))
    keyboardVisible = true
  }
  var inputCursorUTF16Offset: Int {
    let clamped = min(max(0, inputCursorOffset), inputText.count)
    let idx = inputText.index(inputText.startIndex, offsetBy: clamped)
    return inputText.utf16.distance(from: inputText.startIndex, to: idx)
  }
  func insertAtCursor(_ text: String) {
    guard !text.isEmpty else { return }
    let clamped = min(max(0, inputCursorOffset), inputText.count)
    let idx = inputText.index(inputText.startIndex, offsetBy: clamped)
    inputText.insert(contentsOf: text, at: idx)
    inputCursorOffset = clamped + text.count
  }
  func moveInputCursor(_ delta: Int) {
    let clamped = min(max(0, inputCursorOffset), inputText.count)
    if delta > 0 && clamped >= inputText.count {
      inputBarFocus = keyboardSecret ? .phonePairing : .microphone
      return
    }
    inputCursorOffset = min(max(0, clamped + delta), inputText.count)
  }
  func acceptSystemText(_ text: String) {
    guard keyboardVisible, !keyboardSecret else { return }
    inputText = text.components(separatedBy: .newlines).joined(separator: " ")
    inputCursorOffset = inputText.count
    clearPinyin(); candidateFocus = false
  }
  func finishTextEntry(commit: Bool) {
    systemTextView?.finishInput(commit: commit)
    if commit {
      switch textEntryTarget {
      case .overviewSearch: searchLibraryOverview(keyboardDraft)
      case .smbAddress: smb.address = keyboardDraft
      case .smbUsername: smb.username = keyboardDraft
      case .smbPassword: smb.password = keyboardDraft
      case .metadataQuery:
        metadata.query = keyboardDraft
        metadata.search()
      case .metadataToken: metadata.saveToken(keyboardDraft)
      case .localPath: localFolders.openAddress(keyboardDraft)
      case .pluginPath: pluginFolders.openAddress(keyboardDraft)
      case .pluginSourceURL: pluginManager.addSource(keyboardDraft)
      case .pluginSourceReference: pluginManager.saveSourceReference(keyboardDraft)
      case .moduleReference:
        if let owner = moduleLookupOwner { lookupModule(keyboardDraft, owner: owner) }
      case .wifiPassword:
        if let ssid = pendingWiFiSSID {
          wifi.connect(ssid: ssid, password: keyboardDraft)
        }
      case .moonlightHost:
        addMoonlightHost(keyboardDraft)
      case .iptvSourceURL:
        addCustomIPTVSource(keyboardDraft)
      case .assistantPrompt:
        let cmd = keyboardDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cmd.isEmpty {
          deepSeekHarness.isOverlayPresented = true
          deepSeekHarness.submitCommand(cmd)
        }
      case .assistantAPIKey:
        deepSeekHarness.saveAPIKey(keyboardDraft)
        showToast(deepSeekHarness.hasAPIKey ? L("已安全保存 API Key") : L("已清除 API Key"))
      case .assistantModel:
        var next = deepSeekHarness.config
        next.model = keyboardDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        deepSeekHarness.saveConfig(next)
        showToast(L("已更新模型：\(next.effectiveModel)"))
      case .assistantBaseURL:
        var next = deepSeekHarness.config
        next.baseURL = keyboardDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        deepSeekHarness.saveConfig(next)
        showToast(next.baseURL.isEmpty ? L("已恢复默认接口地址") : L("已更新接口地址"))
      case .search:
        if section == .bilibili, moduleSupportsSearch {
          if hasBilibiliTabs {
            bilibiliChannel = .search
            bilibiliLastSearch = search
            if !search.isEmpty { focusFirstModuleItemOnLoad = true }
          }
          if search.isEmpty && hasBilibiliTabs {
            online = []; moduleNextPage = nil; moduleLoadFailure = nil; moduleNeedsLogin = false
          } else {
            loadModule(action: search.isEmpty ? "browse" : "search", input: ["query": search])
          }
        }
        rebuildFocus()
      }
    }
    keyboardVisible = false
    keyboardDraft = ""
    moduleLookupOwner = nil
    pendingWiFiSSID = nil
    if let savedKeyboardMode { (chinese, uppercase) = savedKeyboardMode }
    savedKeyboardMode = nil
    textEntryTarget = .search
    clearPinyin()
  }
  func pressKey(_ key: String) {
    switch key {
    case "符号":
      finishComposition()
      keyboardSymbols.toggle()
      keyboardFocus = FocusGrid(rows: keyboardRows.map(\.count))
      candidateFocus = false
    case "中/英":
      guard !keyboardSecret else { return }
      finishComposition()
      chinese.toggle()
      candidateFocus = false
    case "大小写":
      finishComposition()
      chinese = false
      uppercase.toggle()
      candidateFocus = false
    case "空格":
      if chinese, !composing.isEmpty { commitCandidate() } else { insertAtCursor(" ") }
    case "退格": backspace()
    case "清空":
      inputText = ""
      inputCursorOffset = 0
      clearPinyin()
    case "听写": requestSystemDictation()
    case "完成":
      systemTextView?.finishInput(commit: true)
      finishComposition()
      if textEntryTarget != .search {
        finishTextEntry(commit: true)
        return
      }
      keyboardVisible = false
      if section == .bilibili, moduleSupportsSearch {
        if hasBilibiliTabs {
          bilibiliChannel = .search
          bilibiliLastSearch = search
          if !search.isEmpty { focusFirstModuleItemOnLoad = true }
        }
        if search.isEmpty && hasBilibiliTabs {
          online = []; moduleNextPage = nil; moduleLoadFailure = nil; moduleNeedsLogin = false
        } else {
          loadModule(action: search.isEmpty ? "browse" : "search", input: ["query": search])
        }
      }
      rebuildFocus()
    default:
      if chinese && !keyboardSymbols, key == "'" || key.rangeOfCharacter(from: .letters) != nil {
        insertPinyin(key.lowercased())
      } else {
        finishComposition()
        insertAtCursor(uppercase ? key.uppercased() : key.lowercased())
      }
    }
  }
  func commitCandidate() {
    if candidateIndex < candidates.count {
      applyPinyin(2, Int32(candidateIndex))
      candidateFocus = !composing.isEmpty
    } else if candidateActions.indices.contains(candidateIndex) {
      applyPinyin(1, candidateActions[candidateIndex] == "上一页" ? 0xff55 : 0xff56)
    } else {
      finishComposition()
    }
  }
  func backspace() {
    if !pinyin.state.input.isEmpty {
      applyPinyin(1, 0xff08)
    } else if !inputText.isEmpty {
      let clamped = min(max(0, inputCursorOffset), inputText.count)
      if clamped > 0 {
        let idx = inputText.index(inputText.startIndex, offsetBy: clamped - 1)
        inputText.remove(at: idx)
        inputCursorOffset = clamped - 1
      }
    }
  }
  private func applyPinyin(_ operation: Int32, _ argument: Int32 = 0) {
    do {
      let result = try pinyin.apply(operation, argument)
      insertAtCursor(result.commit)
      composing = result.preedit
      candidateIndex = 0
    } catch { notice = error.localizedDescription }
  }
  private func insertPinyin(_ text: String) {
    guard pinyin.ready else {
      applyPinyin(0)
      return
    }
    guard pinyin.state.input.utf8.count + text.utf8.count <= 256 else { return }
    for character in text.utf8 { applyPinyin(1, Int32(character)) }
  }
  func clearPinyin() {
    if pinyin.ready { _ = try? pinyin.apply(3) }
    composing = ""
    candidateIndex = 0
    candidateFocus = false
  }
  private func finishComposition() {
    guard !pinyin.state.input.isEmpty else { return }
    let raw = pinyin.state.input
    applyPinyin(4)
    // Preserve literal input when the engine cannot commit an unfinished spelling.
    if !pinyin.state.input.isEmpty {
      inputText += raw
      clearPinyin()
    }
    candidateFocus = false
  }
  func handle(_ action: InputAction) {
    handle(action, chromeImportAllowed: true, interactiveLoginAllowed: true)
  }
  func handle(_ action: InputAction, chromeImportAllowed: Bool, interactiveLoginAllowed: Bool) {
    if nativeMedia.isPresented { nativeMedia.handle(action); return }
    if mediaSessionConsent != nil, notice == nil { handleMediaSessionConsent(action); return }
    TVPointerFocus.remoteInput()
    if playbackQualityVisible {
      switch action {
      case .up, .left: qualitySelection = max(0, qualitySelection - 1)
      case .down, .right: qualitySelection = min(bilibiliQualityOptions.count, qualitySelection + 1)
      case .select: choosePlaybackQuality(qualitySelection)
      case .back, .menu: playbackQualityVisible = false; showPlayerControls()
      case .home: playbackQualityVisible = false; stopPlayback()
      default: break
      }
      return
    }
    if playbackEpisodesVisible {
      switch action {
      case .back, .menu:
        playbackEpisodesVisible = false
        showPlayerControls()
      case .home:
        playbackEpisodesVisible = false
        stopPlayback()
      case .up:
        if detailShelf.focusedRegion == .episodes {
          if detailShelf.focusedEpisodeIndex > 0 {
            detailShelf.focusedEpisodeIndex -= 1
          } else if detailShelf.hasMultipleSeasons {
            detailShelf.focusedRegion = .seasons
          }
        }
      case .down:
        if detailShelf.focusedRegion == .seasons {
          detailShelf.focusedRegion = .episodes
        } else if detailShelf.focusedEpisodeIndex + 1 < detailShelf.currentEpisodes.count {
          detailShelf.focusedEpisodeIndex += 1
        }
      case .left:
        if detailShelf.focusedRegion == .seasons {
          detailShelf.selectGroup(detailShelf.selectedGroupIndex - 1)
        } else if detailShelf.focusedEpisodeIndex > 0 {
          detailShelf.focusedEpisodeIndex -= 1
        }
      case .right:
        if detailShelf.focusedRegion == .seasons {
          detailShelf.selectGroup(detailShelf.selectedGroupIndex + 1)
        } else if detailShelf.focusedEpisodeIndex + 1 < detailShelf.currentEpisodes.count {
          detailShelf.focusedEpisodeIndex += 1
        }
      case .select:
        if detailShelf.focusedRegion == .seasons {
          detailShelf.focusedRegion = .episodes
        } else if detailShelf.currentEpisodes.indices.contains(detailShelf.focusedEpisodeIndex) {
          selectInPlayerEpisode(detailShelf.currentEpisodes[detailShelf.focusedEpisodeIndex])
        }
      default: break
      }
      if playbackEpisodesVisible { prewarmFocusedLiveChannelInDrawer() }
      return
    }
    if case .back = action, returnFromTopmostMenu() { return }
    if notice != nil {
      if case .select = action { notice = nil }
      return
    }
    if information.isPresented { information.handle(action); return }
    if navigationCustomizationVisible { handleNavigationCustomization(action); return }
    if appearanceVisible { handleAppearance(action); return }
    if playbackVolumeVisible {
      switch action {
      case .left: playbackVolumeSelection = max(0, playbackVolumeSelection - 1)
      case .right: playbackVolumeSelection = min(2, playbackVolumeSelection + 1)
      case .up: adjustPlaybackVolume(PlaybackVolumeControl.step)
      case .down: adjustPlaybackVolume(-PlaybackVolumeControl.step)
      case .select:
        if playbackVolumeSelection == 1 { togglePlaybackMute() }
        else { adjustPlaybackVolume(playbackVolumeSelection == 0 ? -PlaybackVolumeControl.step : PlaybackVolumeControl.step) }
      case .back, .menu: playbackVolumeVisible = false; showPlayerControls()
      case .home: stopPlayback()
      default: break
      }
      return
    }
    if accountSettingsVisible && !login.isPresented && !keyboardVisible {
      let accounts = accountPlugins
      switch action {
      case .up, .left: accountSettingsIndex = max(0, accountSettingsIndex - 1)
      case .down, .right: accountSettingsIndex = min(max(0, accounts.count - 1), accountSettingsIndex + 1)
      case .select:
        if accounts.indices.contains(accountSettingsIndex) { showLogin(accounts[accountSettingsIndex]) }
        else { accountSettingsVisible = false }
      case .back, .home, .menu: accountSettingsVisible = false
      default: break
      }
      return
    }
    if playbackSpeedVisible {
      switch action {
      case .left, .up: playbackSpeedIndex = max(0, playbackSpeedIndex - 1)
      case .right, .down: playbackSpeedIndex = min(playbackRates.count - 1, playbackSpeedIndex + 1)
      case .select: applyPlaybackRate(playbackRates[playbackSpeedIndex])
      case .back, .menu: playbackSpeedVisible = false; showPlayerControls()
      case .home: stopPlayback()
      default: break
      }
      return
    }
    if watchlist.menuID != nil, notice == nil {
      switch action {
      case .left, .up: watchlist.menuIndex = max(0, watchlist.menuIndex - 1)
      case .right, .down: watchlist.menuIndex = min(2, watchlist.menuIndex + 1)
      case .select: watchlist.activateMenu()
      case .back, .home, .menu: watchlist.menuID = nil
      default: break
      }
      return
    }
    if continueWatching.recoveryPresented, notice == nil {
      guard !continueWatching.recoveryBusy else { return }
      switch action {
      case .left, .up: continueWatching.recoverySelection = 0
      case .right, .down: continueWatching.recoverySelection = continueWatching.recoveryReview == nil ? 0 : 1
      case .select: continueWatching.activateRecovery()
      case .back, .home, .menu: continueWatching.closeRecovery()
      default: break
      }
      return
    }
    if itemActions.isPresented, notice == nil {
      itemActions.handle(action)
      return
    }
    if continueWatching.menuID != nil, notice == nil {
      switch action {
      case .left, .up: continueWatching.menuIndex = max(0, continueWatching.menuIndex - 1)
      case .right, .down: continueWatching.menuIndex = min(2, continueWatching.menuIndex + 1)
      case .select: continueWatching.activateMenu()
      case .back, .home, .menu: continueWatching.menuID = nil
      default: break
      }
      return
    }
    if notice != nil {
      if case .select = action { notice = nil }
      if case .back = action { notice = nil }
      return
    }
    if libraryOverview.isPresented && !keyboardVisible {
      switch action {
      case .left: libraryOverview.move(dx: -1, dy: 0)
      case .right: libraryOverview.move(dx: 1, dy: 0)
      case .up: libraryOverview.move(dx: 0, dy: -1)
      case .down: libraryOverview.move(dx: 0, dy: 1)
      case .select:
        if libraryOverview.versionsPresented { libraryOverview.activate() }
        else if libraryOverview.row == 0 && libraryOverview.column == 1 { presentLibraryOverview() }
        else if libraryOverview.row == 0 && libraryOverview.column == 2 { showOverviewKeyboard() }
        else if libraryOverview.row == 0 && libraryOverview.column == 3 { searchLibraryOverview("") }
        else { libraryOverview.activate() }
      case .back: libraryOverview.back()
      case .home: libraryOverview.close(); returnToOverview = false; navigate(.home)
      default: break
      }
      return
    }
    if romFolders.isPresented && !keyboardVisible {
      switch action {
      case .up: romFolders.move(-1)
      case .down: romFolders.move(1)
      case .left: romFolders.moveColumn(-1)
      case .right: romFolders.moveColumn(1)
      case .select: romFolders.activate()
      case .back, .home: romFolders.close()
      default: break
      }
      return
    }
    if pluginFolders.isPresented && !keyboardVisible {
      switch action {
      case .up: pluginFolders.move(-1)
      case .down: pluginFolders.move(1)
      case .left: pluginFolders.moveColumn(-1)
      case .right: pluginFolders.moveColumn(1)
      case .select: pluginFolders.activate()
      case .back, .home: pluginFolders.close()
      default: break
      }
      return
    }
    if pluginManager.isPresented && !keyboardVisible {
      switch action {
      case .up, .left: pluginManager.move(-1)
      case .down, .right: pluginManager.move(1)
      case .select: pluginManager.activate()
      case .back, .home: pluginManager.back()
      default: break
      }
      return
    }
    if bluetooth.isPresented {
      switch action {
      case .up, .left: bluetooth.move(-1)
      case .down, .right: bluetooth.move(1)
      case .select: bluetooth.activate()
      case .back, .home, .menu: bluetooth.close()
      default: break
      }
      return
    }
    if wifi.isPresented && !keyboardVisible {
      switch action {
      case .up, .left: wifi.move(-1)
      case .down, .right: wifi.move(1)
      case .select: wifi.activate()
      case .back, .home, .menu: wifi.close()
      default: break
      }
      return
    }
    if audioOutputVisible {
      switch action {
      case .back, .home: audioOutputVisible = false
      case .up, .left: audioOutputIndex = max(0, audioOutputIndex - 1)
      case .down, .right: audioOutputIndex = min(audioOutputDevices.count + 1, audioOutputIndex + 1)
      case .select: chooseAudioOutput(audioOutputIndex)
      default: break
      }
      return
    }
    if enginePickerVisible {
      switch action {
      case .back, .home: enginePickerVisible = false
      case .left, .up: enginePickerIndex = max(0, enginePickerIndex - 1)
      case .right, .down:
        enginePickerIndex = min(PlaybackEngineChoice.allCases.count - 1, enginePickerIndex + 1)
      case .select: selectEngine(PlaybackEngineChoice.allCases[enginePickerIndex])
      default: break
      }
      return
    }
    if login.isPresented {
      switch action {
      case .back, .home: login.close()
      case .left, .up: login.move(-1)
      case .right, .down: login.move(1)
      case .select: login.activate(allowChromeImport: chromeImportAllowed, allowInteraction: interactiveLoginAllowed)
      default: break
      }
      return
    }
    if deepSeekHarness.isSettingsPresented && !keyboardVisible {
      switch action {
      case .back, .home, .menu:
        deepSeekHarness.closeSettings()
      case .up, .left:
        deepSeekHarness.settingsSelection = max(0, deepSeekHarness.settingsSelection - 1)
      case .down, .right:
        deepSeekHarness.settingsSelection = min(5, deepSeekHarness.settingsSelection + 1)
      case .select:
        switch deepSeekHarness.settingsSelection {
        case 0:
          var next = deepSeekHarness.config
          next.provider = next.provider == .deepseekOfficial ? .openaiCompatible : .deepseekOfficial
          next.model = next.provider.defaultModel
          next.baseURL = ""
          deepSeekHarness.saveConfig(next)
        case 1: presentAssistantModelInput()
        case 2: presentAssistantAPIKeyInput()
        case 3: presentAssistantBaseURLInput()
        case 4:
          deepSeekHarness.resetSession()
          showToast(L("已重置助手对话"))
        case 5:
          Task { await deepSeekHarness.restartRuntime() }
          showToast(L("正在重启 DeepSeek Harness…"))
        default: break
        }
      default: break
      }
      return
    }
    if deepSeekHarness.isOverlayPresented && !keyboardVisible {
      let maxChip = max(0, deepSeekHarness.quickCommands.count - 1)
      switch action {
      case .back, .home, .menu:
        deepSeekHarness.closeOverlay()
      case .up:
        if deepSeekHarness.overlayQuickSelection >= 0 {
          deepSeekHarness.overlayQuickSelection = -1
        } else {
          deepSeekHarness.overlayQuickSelection = -2
        }
      case .down:
        if deepSeekHarness.overlayQuickSelection == -2 {
          deepSeekHarness.overlayQuickSelection = -1
        } else if deepSeekHarness.overlayQuickSelection == -1 {
          deepSeekHarness.overlayQuickSelection = 0
        }
      case .left:
        if deepSeekHarness.overlayQuickSelection > 0 {
          deepSeekHarness.overlayQuickSelection -= 1
        } else if deepSeekHarness.overlayQuickSelection == 0 {
          deepSeekHarness.overlayQuickSelection = -1
        }
      case .right:
        if deepSeekHarness.overlayQuickSelection == -1 {
          deepSeekHarness.overlayQuickSelection = 0
        } else if deepSeekHarness.overlayQuickSelection >= 0 {
          deepSeekHarness.overlayQuickSelection = min(maxChip, deepSeekHarness.overlayQuickSelection + 1)
        }
      case .select:
        if deepSeekHarness.overlayQuickSelection == -2 {
          deepSeekHarness.openSettings()
        } else if deepSeekHarness.overlayQuickSelection == -1 {
          if deepSeekHarness.hasAPIKey {
            presentAssistantPromptInput()
          } else {
            deepSeekHarness.openSettings()
          }
        } else if deepSeekHarness.quickCommands.indices.contains(deepSeekHarness.overlayQuickSelection) {
          deepSeekHarness.submitCommand(deepSeekHarness.quickCommands[deepSeekHarness.overlayQuickSelection])
        }
      default: break
      }
      return
    }
    if phoneCompanion.isPanelPresented {
      switch action {
      case .back, .home, .menu: phoneCompanion.isPanelPresented = false
      case .left, .up: phoneCompanion.panelSelection = max(0, phoneCompanion.panelSelection - 1)
      case .right, .down: phoneCompanion.panelSelection = min(1, phoneCompanion.panelSelection + 1)
      case .select:
        if phoneCompanion.panelSelection == 0 {
          phoneCompanion.regeneratePin(); showToast(L("已刷新配对码"))
        } else {
          phoneCompanion.revokeAllDevices(); showToast(L("已解绑所有手机"))
        }
      default: break
      }
      return
    }
    if keyboardVisible {
      if phonePairingTabVisible {
        switch action {
        case .back, .menu, .select:
          phonePairingTabVisible = false
        case .home:
          phonePairingTabVisible = false
          finishTextEntry(commit: false)
          rebuildFocus()
        default: break
        }
        return
      }
      switch action {
      case .delete:
        _ = stopSystemDictationIfActive()
        backspace()
      case .text(let text):
        if chinese,
          text.unicodeScalars.allSatisfy({
            (65...90).contains($0.value) || (97...122).contains($0.value) || $0.value == 39
          })
        {
          insertPinyin(text.lowercased())
        } else {
          finishComposition()
          insertAtCursor(text)
        }
      case .back:
        if stopSystemDictationIfActive() {
          return
        }
        if inputBarFocus == .textField, (!composing.isEmpty || !inputText.isEmpty) {
          backspace()
        } else {
          finishTextEntry(commit: false)
          rebuildFocus()
        }
      case .up:
        if inputBarFocus != .none {
          break
        } else if candidateFocus {
          candidateFocus = false
          inputBarFocus = .textField
          inputCursorOffset = min(max(0, inputCursorOffset), inputText.count)
        } else if keyboardFocus.row == 0 {
          if !candidates.isEmpty {
            candidateFocus = true
          } else {
            inputBarFocus = .textField
            inputCursorOffset = min(max(0, inputCursorOffset), inputText.count)
          }
        } else {
          keyboardFocus.move(dx: 0, dy: -1)
        }
      case .down:
        if inputBarFocus != .none {
          inputBarFocus = .none
          if !candidates.isEmpty { candidateFocus = true }
        } else if candidateFocus {
          candidateFocus = false
        } else {
          keyboardFocus.move(dx: 0, dy: 1)
        }
      case .left:
        if inputBarFocus == .phonePairing {
          inputBarFocus = keyboardSecret ? .textField : .microphone
          if inputBarFocus == .textField { inputCursorOffset = inputText.count }
        } else if inputBarFocus == .microphone {
          inputBarFocus = .textField
          inputCursorOffset = inputText.count
        } else if inputBarFocus == .textField {
          moveInputCursor(-1)
        } else if candidateFocus {
          candidateIndex = max(0, candidateIndex - 1)
        } else {
          keyboardFocus.move(dx: -1, dy: 0)
        }
      case .right:
        if inputBarFocus == .textField {
          moveInputCursor(1)
        } else if inputBarFocus == .microphone {
          inputBarFocus = .phonePairing
        } else if inputBarFocus == .phonePairing {
          break
        } else if candidateFocus {
          candidateIndex = min(max(0, candidateActions.count - 1), candidateIndex + 1)
        } else {
          keyboardFocus.move(dx: 1, dy: 0)
        }
      case .select:
        if inputBarFocus == .textField {
          _ = stopSystemDictationIfActive()
          pressKey("完成")
        } else if inputBarFocus == .microphone {
          requestSystemDictation()
        } else if inputBarFocus == .phonePairing {
          _ = stopSystemDictationIfActive()
          phonePairingTabVisible = true
        } else if candidateFocus {
          commitCandidate()
        } else {
          pressKey(keyboardRows[keyboardFocus.row][keyboardFocus.column])
        }
      default: break
      }
      return
    }
    if libraryBrowser.isPresented {
      switch action {
      case .up: libraryBrowser.move(dx: 0, dy: -1)
      case .down: libraryBrowser.move(dx: 0, dy: 1)
      case .left: libraryBrowser.move(dx: -1, dy: 0)
      case .right: libraryBrowser.move(dx: 1, dy: 0)
      case .select: libraryBrowser.activate()
      case .back, .menu: libraryBrowser.close()
      case .home: libraryBrowser.close(); navigate(.home)
      default: break
      }
      return
    }
    if checkingModuleContinuation {
      switch action {
      case .back, .menu, .select: cancelCheckingModuleContinuation()
      case .home: stopPlayback()
      default: break
      }
      return
    }
    if episodeChoices != nil {
      switch action {
      case .up, .left: episodeChoiceIndex = max(0, episodeChoiceIndex - 1)
      case .down, .right: episodeChoiceIndex = min(episodeChoices?.candidates.count ?? 0, episodeChoiceIndex + 1)
      case .select: activateEpisodeChoice()
      case .back, .home, .menu: dismissEpisodeChoices()
      default: break
      }
      return
    }
    if playbackTracks.isPresented {
      switch action {
      case .up, .left: playbackTracks.move(-1)
      case .down, .right: playbackTracks.move(1)
      case .select: playbackTracks.activate()
      case .back, .home, .menu: playbackTracks.close()
      default: break
      }
      return
    }
    if videoPresentation.isPresented {
      switch action {
      case .up, .left: videoPresentation.move(-1)
      case .down, .right: videoPresentation.move(1)
      case .select: videoPresentation.activate()
      case .back, .home: videoPresentation.close()
      default: break
      }
      return
    }
    if savedSources.isPresented {
      switch action {
      case .up: savedSources.move(-1)
      case .down: savedSources.move(1)
      case .left: savedSources.moveColumn(-1)
      case .right: savedSources.moveColumn(1)
      case .select: savedSources.activate()
      case .menu: savedSources.moveColumn(1)
      case .back, .home: savedSources.back()
      default: break
      }
      return
    }
    if sourceSetup.isPresented && !localFolders.isPresented && !smb.isPresented {
      switch action {
      case .left: sourceSetup.move(-1)
      case .right: sourceSetup.move(1)
      case .up: sourceSetup.moveVertical(-1)
      case .down: sourceSetup.moveVertical(1)
      case .select: sourceSetup.activate()
      case .back, .home: continueWithoutLocalSource(destination: .home)
      default: break
      }
      return
    }
    if localFolders.isPresented {
      switch action {
      case .back, .home: localFolders.close()
      case .up: localFolders.move(-1)
      case .down: localFolders.move(1)
      case .left: localFolders.moveColumn(-1)
      case .right: localFolders.moveColumn(1)
      case .select: localFolders.activate()
      default: break
      }
      return
    }
    if automaticMetadata.isPresented && !metadata.isPresented {
      switch action {
      case .back, .home:
        if automaticMetadata.phase == "running" {
          automaticMetadata.cancel()
        } else {
          automaticMetadata.close()
        }
      case .up, .left: automaticMetadata.move(-1)
      case .down, .right: automaticMetadata.move(1)
      case .select: automaticMetadata.activate()
      default: break
      }
      return
    }
    if metadata.isPresented {
      switch action {
      case .back, .home: metadata.close()
      case .up: metadata.moveVertical(-1)
      case .down: metadata.moveVertical(1)
      case .left: metadata.moveHorizontal(-1)
      case .right: metadata.moveHorizontal(1)
      case .select: metadata.activate()
      default: break
      }
      return
    }
    if smb.isPresented {
      switch action {
      case .back: smb.back()
      case .home: smb.close()
      case .up, .left: smb.move(-1)
      case .down, .right: smb.move(1)
      case .select: smb.activate()
      default: break
      }
      return
    }
    if preparingPlayback || loadingNextVideo {
      switch action {
      case .back: stopPlayback()
      case .home:
        stopPlayback()
        navigate(.home)
      default: break
      }
      return
    }
    if playbackPresented {
      if playbackInterruption != nil {
        switch action {
        case .left: playbackInterruptionButton = 0
        case .right: playbackInterruptionButton = 1
        case .select: playbackInterruptionCommand(playbackInterruptionButton)
        case .back, .home: stopPlayback()
        default: break
        }
        return
      }
      if playbackCompleted {
        if case .back = action { returnAfterPlayback() }
        if case .home = action { returnAfterPlayback() }
        return
      }
      switch action {
      case .back:
        if playerControlsVisible { cancelPlayerScrub(); controlsTask?.cancel(); playerControlsVisible = false }
        else { stopPlayback() }
      case .home: stopPlayback()
      case .left:
        if playerControlsVisible {
          if playerTimelineFocused { movePlayerScrub(acceleratedSeekDelta(direction: -1)) } else { resetSeekAcceleration(); movePlayerControl(-1) }
          showPlayerControls()
        } else if isLiveBroadcastPlayback, hasInPlayerEpisodes {
          openInPlayerEpisodes()
        } else {
          quickSeekPlayback(by: acceleratedSeekDelta(direction: -1))
        }
      case .right:
        if playerControlsVisible {
          if playerTimelineFocused { movePlayerScrub(acceleratedSeekDelta(direction: 1)) } else { resetSeekAcceleration(); movePlayerControl(1) }
          showPlayerControls()
        } else if isLiveBroadcastPlayback, hasInPlayerEpisodes {
          openInPlayerEpisodes()
        } else {
          quickSeekPlayback(by: acceleratedSeekDelta(direction: 1))
        }
      case .up:
        if playerControlsVisible {
          if !isLiveBroadcastPlayback, playerScrub == nil { beginPlayerScrub() }
        } else {
          adjustPlaybackVolumeWithHUD(PlaybackVolumeControl.step)
        }
      case .down:
        if playerControlsVisible {
          cancelPlayerScrub(); playerButton = 1; showPlayerControls()
        } else {
          adjustPlaybackVolumeWithHUD(-PlaybackVolumeControl.step)
        }
      case .menu: showPlayerControls()
      case .select:
        if playerTimelineFocused { if playerScrub != nil { _ = commitPlayerScrub() } }
        else { playerCommand(playerControlsVisible ? playerButton : 1) }
      default: break
      }
      return
    }
    if let currentDetail = detail {
      switch action {
      case .up:
        switch detailShelf.focusedRegion {
        case .episodes:
          detailShelf.focusedRegion = detailShelf.hasMultipleSeasons ? .seasons : .actions
        case .seasons:
          detailShelf.focusedRegion = .actions
        case .actions:
          break
        }
      case .down:
        switch detailShelf.focusedRegion {
        case .actions:
          if detailShelf.hasMultipleSeasons {
            detailShelf.focusedRegion = .seasons
          } else if detailShelf.hasShelfItems {
            detailShelf.focusedRegion = .episodes
          }
        case .seasons:
          if !detailShelf.currentEpisodes.isEmpty {
            detailShelf.focusedRegion = .episodes
          }
        case .episodes:
          break
        }
      case .left:
        switch detailShelf.focusedRegion {
        case .actions:
          detailAction = max(0, detailAction - 1)
        case .seasons:
          let nextIdx = max(0, detailShelf.selectedGroupIndex - 1)
          detailShelf.selectSeason(nextIdx, currentItemID: currentDetail.id)
        case .episodes:
          detailShelf.focusedEpisodeIndex = max(0, detailShelf.focusedEpisodeIndex - 1)
        }
      case .right:
        switch detailShelf.focusedRegion {
        case .actions:
          detailAction = min(max(0, detailControls(for: currentDetail).count - 1), detailAction + 1)
        case .seasons:
          let nextIdx = min(max(0, detailShelf.groups.count - 1), detailShelf.selectedGroupIndex + 1)
          detailShelf.selectSeason(nextIdx, currentItemID: currentDetail.id)
        case .episodes:
          detailShelf.focusedEpisodeIndex = min(max(0, detailShelf.currentEpisodes.count - 1), detailShelf.focusedEpisodeIndex + 1)
        }
      case .menu:
        presentItemActions(for: currentDetail)
      case .back, .home:
        playbackRequestID = UUID()
        loading = false
        closeHistoryDetail()
      case .select:
        switch detailShelf.focusedRegion {
        case .actions:
          let controls = detailControls(for: currentDetail)
          if controls.indices.contains(detailAction) { performDetailControl(controls[detailAction], item: currentDetail) }
        case .seasons:
          if !detailShelf.currentEpisodes.isEmpty {
            detailShelf.focusedRegion = .episodes
          }
        case .episodes:
          let eps = detailShelf.currentEpisodes
          if eps.indices.contains(detailShelf.focusedEpisodeIndex) {
            playFromDetailShelf(eps[detailShelf.focusedEpisodeIndex])
          }
        }
      default: break
      }
      return
    }
    if setupGuideVisible {
      let count = guideActions.count
      let indices = Array(0..<count) + (setupGuideStep > 0 ? [count]:[]) + [count + 2,count + 1]
      let index = indices.firstIndex(of:setupGuideSelection) ?? 0
      switch action {
      case .up,.left: setupGuideSelection = indices[max(0,index - 1)]
      case .down,.right: setupGuideSelection = indices[min(indices.count - 1,index + 1)]
      case .select: activateSetupGuide()
      case .back,.menu:
        if setupGuideStep > 0 { setupGuideStep -= 1; setupGuideSelection = 0 }
        else { finishSetupGuide(completed:false) }
      case .home: finishSetupGuide(completed:false); navigate(.home)
      default: break
      }
      return
    }
    if contextSidebarVisible {
      handleContextSidebar(action)
      return
    }
    switch action {
    case .up: moveMainFocus(dx: 0, dy: -1)
    case .down: moveMainFocus(dx: 0, dy: 1)
    case .left: moveMainFocus(dx: -1, dy: 0)
    case .right: moveMainFocus(dx: 1, dy: 0)
    case .select: activate()
    case .back:
      if !backModuleFolder() && !backLibraryCollection() {
        if section == .library && returnToOverview { returnToOverview = false; presentLibraryOverview(reload: false) }
        else if section == .bilibili, let id = activePlugin?.id, id != "mtv.bilibili", id != "mtv.quark" { navigate(.extensions) }
        else { navigate(.home) }
      }
    case .home: navigate(.home)
    case .menu:
      if section == .home, focus.row == 3, continueWatching.entries.indices.contains(focus.column) {
        continueWatching.menu(continueWatching.entries[focus.column].id)
      } else if section == .home, focus.row == watchlistRow, watchlist.entries.indices.contains(focus.column) {
        watchlist.menu(watchlist.entries[focus.column].id)
      } else if section == .extensions, focus.row >= installedAppFocusOffset,
        installedAppRows.indices.contains(focus.row - installedAppFocusOffset),
        installedAppRows[focus.row - installedAppFocusOffset].indices.contains(focus.column) {
        presentInstalledAppActions(installedAppRows[focus.row - installedAppFocusOffset][focus.column])
      } else if let focusedItem = focusedGridMediaItem() {
        presentItemActions(for: focusedItem)
      } else { deepSeekHarness.openOverlay() }
    default: break
    }
  }
  func handleCompanionInput(_ rawText: String, submit: Bool) -> String {
    let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return L("输入为空") }
    if keyboardVisible {
      clearPinyin()
      inputText = trimmed
      if submit {
        if textEntryTarget == .search {
          keyboardVisible = false
          keyboardDraft = ""
          if let savedKeyboardMode { (chinese, uppercase) = savedKeyboardMode }
          savedKeyboardMode = nil
          if section == .bilibili {
            if isRetroArchModule { loadRetroArch(query: trimmed) }
            else {
              if hasBilibiliTabs {
                bilibiliChannel = .search
                bilibiliLastSearch = trimmed
                focusFirstModuleItemOnLoad = true
              }
              loadModule(action: "search", input: ["query": trimmed])
            }
          } else {
            rootBrowseCache = nil
            rebuildFocus()
          }
          showToast(L("正在搜索：") + trimmed)
        } else {
          finishTextEntry(commit: true)
          rebuildFocus()
          showToast(L("已填入手机输入"))
        }
      }
      return L("已发送到电视")
    }
    guard let route = PhoneCompanionInputRouter.route(trimmed) else { return L("输入为空") }
    switch route {
    case .bilibiliLookup(let reference):
      if let bili = plugins.first(where: { $0.id == "mtv.bilibili" }) {
        if playbackPresented { stopPlayback() }
        openModule(bili)
        lookupModule(reference, owner: "mtv.bilibili")
        showToast(L("正在打开手机推送的 B 站视频"))
        return L("已推送到 B 站打开")
      }
      return L("未找到 B 站模块")
    case .search(let query):
      if playbackPresented { stopPlayback() }
      detail = nil
      search = query
      if section == .bilibili {
        if isRetroArchModule { loadRetroArch(query: query) }
        else {
          if hasBilibiliTabs {
            bilibiliChannel = .search
            bilibiliLastSearch = query
            focusFirstModuleItemOnLoad = true
          }
          loadModule(action: "search", input: ["query": query])
        }
      } else {
        navigate(.library)
        search = query
        rootBrowseCache = nil
        rebuildFocus()
      }
      showToast(L("手机搜索：") + query)
      return L("已在电视开始搜索")
    }
  }
  func handleCompanionControl(_ action: String) {
    switch action {
    case "up": handle(.up)
    case "down": handle(.down)
    case "left": handle(.left)
    case "right": handle(.right)
    case "select": handle(.select)
    case "back": handle(.back)
    case "home": handle(.home)
    case "menu": handle(.menu)
    case "playPause":
      if playbackPresented { playerCommand(1) } else { handle(.select) }
    case "seekBack":
      if playbackPresented { quickSeekPlayback(by: -10) } else { handle(.left) }
    case "seekForward":
      if playbackPresented { quickSeekPlayback(by: 10) } else { handle(.right) }
    default: break
    }
  }
  func performSetting(_ setting: TVSetting) {
    settingsGroup = setting.row; settingsSidebarFocus = false
    focus.select(row: setting.row, column: setting.column)
    switch setting {
    case .sources: presentSavedSources()
    case .addFolder: chooseRoot()
    case .nas: smb.present()
    case .scan: scanLibrary(forceFull: true)
    case .engine:
      guard CommandLine.arguments.contains("--ui-smoke") else { return }
      enginePickerIndex = PlaybackEngineChoice.allCases.firstIndex(of: preferredEngine) ?? 0
      enginePickerVisible = true
    case .audio: presentAudioOutputs()
    case .loudness:
      loudnessEqualization.toggle()
      if !CommandLine.arguments.contains("--ui-smoke") {
        UserDefaults.standard.set(loudnessEqualization, forKey: "mtv.audio.loudnessEqualization")
      }
    case .metadata: prepareAutomaticMetadata()
    case .fullscreen: NSApp.keyWindow?.toggleFullScreen(nil)
    case .phoneCompanion:
      phoneCompanion.panelSelection = 0
      phoneCompanion.isPanelPresented = true
    case .aiAssistant:
      deepSeekHarness.openSettings()
    case .wifi:
      wifi.present()
    case .bluetooth:
      bluetooth.present()
    case .accounts:
      for plugin in accountPlugins { login.refresh(plugin) }
      accountSettingsIndex = 0; accountSettingsVisible = true
    case .history: continueWatching.presentRecovery()
    case .plugins: pluginManager.present()
    case .about: presentSetupGuide()
    case .information: information.present()
    case .appearance: appearanceSelection = TVAppearance.allCases.firstIndex(of: appearance) ?? 0; appearanceVisible = true
    case .navigation: navigationCustomizationIndex = 0; navigationCustomizationVisible = true
    }
  }
  func presentAssistantPromptInput() {
    textEntryTarget = .assistantPrompt
    inputText = ""
    inputCursorOffset = 0
    keyboardDraft = ""
    clearPinyin()
    keyboardSession = UUID()
    keyboardVisible = true
  }
  func presentAssistantAPIKeyInput() {
    textEntryTarget = .assistantAPIKey
    inputText = ""
    inputCursorOffset = 0
    keyboardDraft = ""
    clearPinyin()
    keyboardSession = UUID()
    keyboardVisible = true
  }
  func presentAssistantModelInput() {
    textEntryTarget = .assistantModel
    inputText = deepSeekHarness.config.effectiveModel
    inputCursorOffset = inputText.count
    keyboardDraft = inputText
    clearPinyin()
    keyboardSession = UUID()
    keyboardVisible = true
  }
  /// Processes a real local audio file through MacTV's on-device SFSpeechRecognizer using the exact
  /// context-sensitive voice routing rule:
  /// - Active text input -> voice dictation into inputText (never opens AI assistant).
  /// - No active text input -> opens compact AI assistant and executes the recognized voice command.
  func handleVoiceAudioFile(url: URL, executeAssistant: Bool = true) async -> [String: Any] {
    if keyboardVisible {
      guard !keyboardSecret, !login.isPresented else {
        return ["ok": false, "route": "ignored", "error": "secret-or-login-active"]
      }
      let res = await deepSeekHarness.voiceEngine.transcribeAudioFile(url: url, mode: .dictation)
      guard res.ok, !res.transcript.isEmpty else {
        return ["ok": false, "route": "dictation", "transcript": res.transcript, "error": res.error ?? "empty"]
      }
      acceptSystemText(res.transcript)
      return [
        "ok": true,
        "route": "dictation",
        "transcript": res.transcript,
        "inputText": inputText,
        "assistantOpened": deepSeekHarness.isOverlayPresented,
      ]
    }
    guard !login.isPresented else {
      return ["ok": false, "route": "ignored", "error": "login-active"]
    }
    deepSeekHarness.openOverlay(style: .voiceCompact)
    let res = await deepSeekHarness.voiceEngine.transcribeAudioFile(url: url, mode: .assistant)
    guard res.ok, !res.transcript.isEmpty else {
      return ["ok": false, "route": "assistant", "transcript": res.transcript, "error": res.error ?? "empty"]
    }
    if !executeAssistant {
      return ["ok": true, "route": "assistant", "transcript": res.transcript, "assistantOpened": deepSeekHarness.isOverlayPresented]
    }
    let turn = await deepSeekHarness.runPrompt(res.transcript)
    return [
      "ok": turn.ok,
      "route": "assistant",
      "transcript": res.transcript,
      "reply": turn.reply,
      "tools": turn.tools,
      "section": section.rawValue,
      "activePlugin": activePlugin?.id ?? "",
      "playbackPresented": playbackPresented,
      "playbackTitle": playbackTitle,
      "volumePercent": Int(round(playbackVolume * 100)),
    ]
  }

  func presentAssistantBaseURLInput() {
    textEntryTarget = .assistantBaseURL
    inputText = deepSeekHarness.config.baseURL
    inputCursorOffset = inputText.count
    keyboardDraft = inputText
    clearPinyin()
    keyboardSession = UUID()
    keyboardVisible = true
  }
  func activate() {
    let row = focus.row
    let col = focus.column
    if row == 0 {
      focusNavigation(at: col)
      return
    }
    if section == .home, row == 1 {
      if let selectedHero { activateCard(selectedHero) }
      else if needsSMBReconnect { reconnectSMB() }
      else { presentSourceSetup() }
      return
    }
    if section == .home, row == 2 {
      if col == 0 {
        navigate(.library)
      } else if col <= homePlugins.count {
        openModule(homePlugins[col - 1])
      } else {
        showKeyboard()
      }
      return
    }
    if section == .home, row == 3, !continueWatching.entries.isEmpty {
      if continueWatching.entries.indices.contains(col) { continueWatching.open(continueWatching.entries[col].id) }
      return
    }
    if section == .home, row == watchlistRow, !watchlist.entries.isEmpty {
      if watchlist.entries.indices.contains(col) { watchlist.open(watchlist.entries[col].id) }
      return
    }
    if section == .extensions {
      let pluginRowIdx = row - 1
      if pluginRowIdx >= 0 && pluginRowIdx < appPluginRows.count {
        let rowItems = appPluginRows[pluginRowIdx]
        if rowItems.indices.contains(col) {
          let plugin = rowItems[col]
          focusFirstModuleItemOnLoad = true
          openModule(plugin)
        }
      } else {
        let appRowIdx = row - installedAppFocusOffset
        if installedAppRows.indices.contains(appRowIdx),
          installedAppRows[appRowIdx].indices.contains(col) {
          launchInstalledApp(installedAppRows[appRowIdx][col])
        }
      }
      return
    }
    if section == .settings {
      if settingsSidebarFocus { settingsSidebarFocus = false; return }
      if let setting = TVSetting.visibleSetting(row: row, column: col) { performSetting(setting) }
      return
    }
    if hasContextSidebar, mediaRows.isEmpty, row == mediaFocusOffset, !moduleHasFooter {
      if section == .library && !hasLibrarySource {
        presentSourceSetup()
      } else if section == .bilibili, moduleNeedsLogin, let plugin = activePlugin, plugin.manifest.authentication != nil {
        showLogin(plugin)
      } else {
        openContextSidebar()
      }
      return
    }
    if !hasContextSidebar, hasBilibiliTabs, row == bilibiliChannelRow {
      if BilibiliChannel.allCases.indices.contains(col), BilibiliChannel.allCases[col] == .search, bilibiliChannel == .search {
        showKeyboard()
      } else {
        selectBilibiliChannel(at: col, openSearchIfEmpty: true)
      }
      return
    }
    if !hasContextSidebar, hasRetroArchSystemTabs, row == bilibiliChannelRow {
      if retroArchSystems.indices.contains(col) { selectRetroArchSystem(retroArchSystems[col]) }
      return
    }
    if !hasContextSidebar && ((section == .library && row == 1) || (section == .bilibili && moduleHasToolbarRow && row == moduleToolbarRow)) {
      if moduleIsStreamlined {
        modulePrimaryAction()
        return
      }
      if isRetroArchModule {
        switch col {
        case 1: loadRetroArch(query: search)
        case 2: presentRetroArchROMFolderPicker()
        case 3: openRetroArchApp()
        default: modulePrimaryAction()
        }
        return
      }
      if section == .bilibili, moduleSupportsLookup, col == moduleLookupColumn { showModuleLookup(); return }
      if section == .library, libraryPath.isEmpty, col == savedSourcesColumn { presentSavedSources(); return }
      if section == .library, libraryPath.isEmpty, col == libraryBrowseColumn { presentLibraryBrowse(); return }
      if section == .library && needsSMBReconnect && col == smbReconnectColumn { reconnectSMB(); return }
      if section == .library, col == 2, let series = libraryPath.first {
        metadata.present(series)
        return
      }
      if section == .library, col == 1, !libraryPath.isEmpty {
        backLibraryCollection()
        return
      }
      if section == .bilibili, col == moduleAccountColumn, let plugin = activePlugin,
        plugin.manifest.authentication != nil
      {
        showLogin(plugin)
        return
      }
      if section == .bilibili {
        modulePrimaryAction()
      } else if section == .library && !hasLibrarySource {
        presentSourceSetup()
      } else {
        showKeyboard()
      }
      return
    }
    if section == .bilibili, row == mediaFocusOffset + mediaRows.count, moduleHasFooter {
      guard !foregroundLoading else { return }
      if moduleLoadFailure != nil { retryModuleLoad(); return }
      if moduleNeedsLogin && online.isEmpty, let plugin = activePlugin, plugin.manifest.authentication != nil {
        showLogin(plugin)
        return
      }
      guard let page = moduleNextPage else { return }
      loadModule(
        action: search.isEmpty ? "browse" : "search", input: ["query": search, "page": page],
        append: true)
      return
    }
    if let item = mediaItem(atRow: row, column: col) { activateCard(item) }
  }
  func showLogin(_ plugin: PluginRecord) {
    resumeModuleOnLoginDismiss = loading
    loadTask?.cancel()
    moduleGeneration = UUID()
    loading = false
    notice = nil
    keyboardVisible = false
    detail = nil
    playbackRequestID = UUID()
    login.present(plugin)
  }
  func chooseRoot() {
    let url = mediaRoot.isEmpty ? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Movies")
      : URL(fileURLWithPath: mediaRoot, isDirectory: true)
    localFolders.present(at: url)
  }
  func showLocalPath() {
    savedKeyboardMode = (chinese, uppercase)
    textEntryTarget = .localPath
    keyboardDraft = localFolders.directory?.path ?? "~/Movies"
    keyboardSymbols = false
    clearPinyin()
    chinese = false
    uppercase = false
    keyboardFocus = FocusGrid(rows: keyboardRows.map(\.count))
    keyboardVisible = true
  }
  func useLocalRoot(_ url: URL, title: String? = nil) {
    sourceEditorReturnsToSavedSources = false
    scanIncremental = nil; scanIncrementalContext = nil
    let url = url.standardizedFileURL
    sourceSwitchID = UUID()
    libraryCommitTask?.cancel()
    libraryScanWorker?.cancel()
    libraryScanTimeout?.cancel()
    sourceNeedsSetup = false
    sourceSetup.close()
    automaticMetadata.close()
    libraryMaintenance.sourceChanged()
    libraryScanID = UUID()
    currentSMBBoundary = nil
    currentSMBProfile = nil
    currentSMBAddress = ""
    smbMountInvalid = false
    networkRecovery.deactivate()
    pendingSMBPlayback = nil
    mediaRoot = url.path
    libraryIndexedAt = nil
    libraryIndexError = nil
    persistSourceSelection(LibrarySourceSelection(path: url.path), title: title)
    navigate(.library)
    applyLibraryItems([])
    restoreLibraryFromIndex()
  }
  func chooseRootUsingSystemPanel() {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.message = "选择影片目录（只读，不移动或重命名文件）"
    panel.begin { [weak self] result in
      if result == .OK, let url = panel.url {
        self?.useLocalRoot(url)
      } else { self?.sourceEditorCancelled() }
    }
  }
  func sourceTitle(for item: MediaItem) -> String {
    item.source == "local"
      ? (currentSMBProfile == nil && currentSMBBoundary == nil ? L("你的影片库") : L("NAS 影片库"))
      : (plugins.first { $0.id == item.source }?.title ?? L("应用"))
  }
  func openInPlayerEpisodes() {
    guard hasInPlayerEpisodes else { return }
    playerControlsVisible = false
    controlsTask?.cancel()
    if let current = playingItem,
       let idx = detailShelf.currentEpisodes.firstIndex(where: { $0.id == current.id || ($0.reference != nil && $0.reference == current.reference) }) {
      detailShelf.focusedRegion = .episodes
      detailShelf.focusedEpisodeIndex = idx
    }
    playbackEpisodesVisible = true
  }
  func selectInPlayerEpisode(_ episode: MediaItem) {
    playbackEpisodesVisible = false
    if let current = playingItem,
       current.id == episode.id || (current.reference != nil && current.reference == episode.reference) {
      showPlayerControls()
      return
    }
    openAdjacentVideo(episode)
  }
  func play(_ item: MediaItem, fromBeginning: Bool = false, preferOriginal: Bool = false, sessionAccessOverride: PluginClient.SessionAccess? = nil, switchingVideo: Bool = false) {
    if item.source == "mtv.iptv" { playIPTVChannel(item); return }
    if item.source == "mtv.youtube" { playYouTubeVideo(item, fromBeginning: fromBeginning); return }
    if item.source == "mtv.netease" { playNetEaseTrack(item); return }
    if item.kind == .photo || item.kind == .audio { openNativeMedia(item); return }
    if item.source == "local" || item.collectionReference != nil {
      syncOrConfigureDetailShelf(for: item)
    } else {
      let siblingVideos = online.filter { !$0.isFolder && $0.kind != .photo && $0.kind != .audio && $0.source == item.source }
      if siblingVideos.count > 1 {
        detailShelf.configureSiblings(for: item, siblings: siblingVideos, title: modulePath.last?.title ?? moduleTitle)
      } else {
        detailShelf.reset()
      }
    }
    mediaSessionConsent = nil
    guard !foregroundLoading else { return }
    if !Self.qualitySupportedSources.contains(item.source) || pendingQualityResume?.itemID != item.id { pendingQualityResume = nil }
    smokePlaybackResolution = [:]
    smokePlaybackFailureDetails = []
    smokeTimeoutGeneration = nil
    if item.source == "local" && needsSMBReconnect {
      // A reconnect preserves the user's explicit starting-point choice by recording it in memory.
      pendingSMBPlayback = PendingSMBPlayback(id: item.id, fromBeginning: fromBeginning)
      reconnectSMB()
      return
    }
    let requestID = UUID()
    playbackRequestID = requestID
    let sessionAccess = sessionAccessOverride ?? moduleSessionAccess
    if item.source != "local", let plugin = plugins.first(where: { $0.id == item.source }) {
      if switchingVideo { preparingPlayback = true }
      loading = true
      playbackResolveTask = Task {
        defer {
          if playbackRequestID == requestID {
            loading = false; playbackResolveTask = nil
            if switchingVideo && preflightTask == nil { preparingPlayback = false }
          }
        }
        do {
          var resolveInput = ["reference": item.reference ?? item.id]
          if plugin.id == "mtv.quark" {
            let ext = URL(fileURLWithPath: item.title).pathExtension.lowercased()
            if !ext.isEmpty, ext.count <= 8, ext.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) {
              resolveInput["container"] = ext
            }
            if preferOriginal || ext == "mkv" || (CommandLine.arguments.contains("--ui-smoke") && CommandLine.arguments.contains("--benchmark-original-file")) {
              resolveInput["original"] = "true"
            }
          }
          if plugin.id == "mtv.bilibili" { resolveInput["quality"] = bilibiliQualityPreference }
          if plugin.id == "mtv.quark" { resolveInput["quality"] = quarkQualityPreference }
          if CommandLine.arguments.contains("--ui-smoke"), let option = CommandLine.arguments.firstIndex(of: "--test-resolve-transport"),
            option + 1 < CommandLine.arguments.count {
            let value = CommandLine.arguments[option + 1]
            guard ["dash", "progressive"].contains(value) else { throw MTVError.message("无效的测试传输选项") }
            resolveInput["transport"] = value
          }
          let data = try await PluginClient.execute(
            plugin, action: "resolve", input: resolveInput, sessionAccess: sessionAccess)
          guard playbackRequestID == requestID, activePlugin?.id == plugin.id, section == .bilibili
          else { return }
          let stream = try JSONDecoder().decode(PlaybackDescriptor.self, from: data)
          if plugin.id == "mtv.bilibili" || plugin.id == "mtv.quark" { receiveBilibiliQuality(stream) }
          markPlaybackBenchmark("resolveComplete")
          let continuation: ModulePlaybackContinuation?
          var resolvedItem = item
          if plugin.id == "mtv.bilibili" {
            if let owner = stream.videoOwner, !owner.isEmpty { resolvedItem.subtitle = String(owner.prefix(160)) }
            if let overview = stream.videoOverview, !overview.isEmpty { resolvedItem.overview = String(overview.prefix(2000)) }
          }
          if let declared = stream.continuation {
            let collection = item.collectionReference ?? modulePath.last?.reference
            let requested = item.reference ?? item.id
            let value = try declared.validated(manifest: plugin.manifest, currentID: item.id,
              expectedCurrent: requested == collection ? nil : requested, expectedCollection: collection)
            continuation = ModulePlaybackContinuation(pluginID: plugin.id, version: plugin.manifest.version, directory: plugin.directory,
              sessionAccess: sessionAccess, currentID: item.id, value: value)
            resolvedItem.reference = value.currentReference; resolvedItem.collectionReference = value.collectionReference
          } else { continuation = nil }
          guard stream.transport == nil || ["indexed-fmp4", "original-matroska"].contains(stream.transport!) else { throw MTVError.message("模块返回了不支持的播放传输") }
          let playbackPorts = plugin.manifest.allowedPlaybackPorts
          guard let url = URL(string: stream.url),
            NetworkPolicy.permitsPlayback(url, domains: plugin.manifest.playbackDomains ?? [], allowedPorts: playbackPorts)
          else { throw MTVError.message("播放地址不在插件声明的播放域名范围") }
          if let expiry = stream.expiresAt, expiry <= Date().timeIntervalSince1970 {
            throw MTVError.message("插件返回的播放地址已过期")
          }
          var request = try RemotePlaybackRequest(url: url, domains: plugin.manifest.playbackDomains ?? [],
            headers: stream.headers ?? [:], referer: plugin.manifest.playbackReferer, allowedPorts: playbackPorts)
          // This development option is off by default. The diagnostic-only
          // approval does not itself enable production media authentication.
          if plugin.id == "mtv.quark", let mediaHost = url.host, FirstPartyMediaScope.isQuarkPlaybackHost(mediaHost) {
            if !CommandLine.arguments.contains("--ui-smoke"), sessionAccess == .stored,
              !hasMediaSessionApproval(pluginID: plugin.id, host: mediaHost) {
              MediaSessionApprovalStore().approveQuarkPlaybackService()
            }
            guard hasMediaSessionApproval(pluginID: plugin.id, host: mediaHost) else {
              mediaSessionConsent = MediaSessionConsent(requestID: requestID, pluginID: plugin.id,
                host: mediaHost, item: item, fromBeginning: fromBeginning)
              mediaSessionConsentSelection = 1
              return
            }
            guard sessionAccess == .stored,
              let credential = try await Task.detached(operation: { try PluginSessionStore().load(pluginID: plugin.id) }).value
            else { throw MTVError.message("夸克播放会话未获当前精确主机授权") }
            try credential.validate(for: plugin.manifest)
            request = try request.authorizingMediaSession(credential, approvedHost: mediaHost,
              quarkPlaybackService: MediaSessionApprovalStore().quarkPlaybackServiceApproved)
          }
          var audio: RemotePlaybackRequest?
          if let value = stream.audioURL {
            guard let audioURL = URL(string: value) else { throw MTVError.message("音频片源地址无效") }
            audio = try RemotePlaybackRequest(url: audioURL, domains: plugin.manifest.playbackDomains ?? [],
              headers: stream.headers ?? [:], referer: plugin.manifest.playbackReferer, allowedPorts: playbackPorts)
          }
          guard stream.transport != "indexed-fmp4" || audio != nil else { throw MTVError.message("索引播放必须提供独立音频地址") }
          if CommandLine.arguments.contains("--ui-smoke") {
            playbackBenchmark?.metadata["nativeMediaSessionHost"] = request.carriesNativeSession ? (url.host ?? "unknown") : "none"
            smokePlaybackResolution = ["plugin": plugin.id, "reference": item.reference ?? item.id,
              "qualityCode": stream.quality ?? -1, "qualityTitle": stream.qualityTitle ?? "", "height": stream.height ?? -1, "bandwidth": stream.bandwidth ?? -1, "availableQualityCodes": (stream.qualities ?? []).filter(\.available).map(\.id), "note": stream.note ?? "", "hasSeparateAudio": audio != nil,
              "mediaHost": url.host ?? "", "headerNames": request.headers.keys.sorted(), "requestedTransport": resolveInput["transport"] ?? "automatic"]
          }
          if stream.transport == "original-matroska" { beginOriginalRemotePlayback(request: request, item: resolvedItem, fromBeginning: fromBeginning) }
          else if !request.requiresNativeLoader && audio == nil { beginPlayback(url: url, item: resolvedItem, fromBeginning: fromBeginning, moduleContinuation: continuation) }
          else { beginRemotePlayback(video: request, audio: audio, item: resolvedItem, indexed: stream.transport == "indexed-fmp4", fromBeginning: fromBeginning, moduleContinuation: continuation) }
        } catch {
          if playbackRequestID == requestID {
            if switchingVideo && playbackCompleted { returnAfterPlayback() }
            if let restart = pendingQualityResume, playingItem?.id == restart.itemID, let player {
              paused = restart.paused; if !restart.paused { player.playImmediately(atRate: playbackRate) }
            }
            pendingQualityResume = nil
            notice = "播放失败：\(error.localizedDescription)"
          }
        }
      }
    } else if item.source == "local", let address = item.url, let url = URL(string: address), url.isFileURL {
      beginPlayback(url: url, item: item, fromBeginning: fromBeginning)
    } else {
      notice = "此卡片没有可播放的媒体地址"
    }
  }
  private func makeSubtitleContext(url: URL, item: MediaItem) -> LocalSubtitlePlaybackContext? {
    guard item.source == "local", url.isFileURL, !mediaRoot.isEmpty else { return nil }
    let root = URL(fileURLWithPath: mediaRoot).standardizedFileURL
    let declared = item.url.flatMap(URL.init(string:))?.standardizedFileURL
    func inside(_ file: URL) -> Bool { file.isFileURL && file.path.hasPrefix(root.path == "/" ? "/" : root.path + "/") }
    guard inside(url) || declared.map(inside) == true else { return nil }
    let access: ScopedFileAccess
    if let boundary = currentSMBBoundary {
      guard let share = try? currentValidatedSMBShare(boundary) else { return nil }
      access = .verifiedSMB(share)
    } else { access = .within(root) }
    return LocalSubtitlePlaybackContext(media: url, item: item, access: access)
  }
  func restartForSubtitle(_ subtitle: PreparedLocalSubtitle?, context: LocalSubtitlePlaybackContext, automatic: Bool = false) -> Bool {
    let engine: PlaybackEngineChoice = CommandLine.arguments.contains("--ui-smoke") && preferredEngine == .vlc ? .vlc : .mpv
    guard localSubtitleContext?.token == context.token, playbackPresented,
      (engine == .mpv ? MPVPlaybackEngine.isAvailable : VLCPlaybackEngine.isAvailable), !Task.isCancelled else { return false }
    let time = player?.currentTime().seconds ?? vlcEngine?.latest?.elapsed ?? elapsed
    let length = player?.currentItem?.duration.seconds ?? duration
    guard time.isFinite, time >= 0 else { return false }
    let position = length.isFinite && length > 0 ? min(time, max(0, length - 0.25)) : time
    let request = SubtitlePlaybackRestart(subtitle: subtitle, position: position, paused: paused, userSubtitleChoice: !automatic, engine: engine)
    beginPlayback(url: context.media, item: context.item, subtitleRestart: request)
    return true
  }
  func beginPlayback(url: URL, item: MediaItem, fromBeginning: Bool = false, subtitleRestart: SubtitlePlaybackRestart? = nil, moduleContinuation: ModulePlaybackContinuation? = nil) {
    if let restart = subtitleRestart, !restart.position.isFinite || restart.position < 0 { notice = "播放位置无效"; return }
    stopPlayback(invalidateRequest: false)
    playbackSelectionReason = ""
    let choice = subtitleRestart?.engine ?? preferredEngine
    let boundary = item.source == "local" ? currentSMBBoundary : nil
    let verifiedShare: MountedSMBShare?
    do { verifiedShare = try currentValidatedSMBShare(boundary) }
    catch { markSMBMountUnavailable(error); notice = error.localizedDescription; return }
    preparingPlayback = true
    let generation = UUID()
    preflightGeneration = generation
    preflightTask = Task { [weak self] in
      do {
        try verifiedShare?.validateCurrentMount()
        let resolved = try await PlaybackPreflight.checkedURL(url, boundary: boundary)
        let selection: PlaybackSelection
        if choice == .automatic {
          selection = try await PlaybackPreflight.inspect(resolved)
        } else {
          selection = PlaybackSelection(engine: choice, asset: nil, reason: subtitleRestart == nil ? "手动选择：" + choice.title : "手动选择外挂字幕 · 从当前位置使用通用播放")
        }
        let containerPlan = selection.engine == .vlc ? try await PlaybackPreflight.vlcContainerPlan(resolved) : .standard
        guard let self, !Task.isCancelled, self.preflightGeneration == generation else { return }
        try verifiedShare?.validateCurrentMount()
        self.preflightTask = nil
        self.preparationWatchdog?.cancel()
        self.preparationWatchdog = nil
        self.preparingPlayback = false
        self.playbackSelectionReason = selection.reason + (selection.engine == .vlc ? " · " + containerPlan.reason : "")
        self.startSelectedPlayback(
          url: resolved, item: item, engine: selection.engine, asset: selection.asset, fromBeginning: fromBeginning, containerPlan: containerPlan, subtitleRestart: subtitleRestart, moduleContinuation: moduleContinuation)
      } catch {
        guard let self, !Task.isCancelled, self.preflightGeneration == generation else { return }
        self.stopPlayback(invalidateRequest: false)
        if (error as? SMBFailure)?.stage == .mountValidation { self.markSMBMountUnavailable(error) }
        self.notice = "无法读取片源：\(error.localizedDescription)"
      }
    }
    watchPlaybackPreparation(generation)
  }
  func beginHeaderPlayback(request: RemotePlaybackRequest, item: MediaItem) {
    beginRemotePlayback(video: request, audio: nil, item: item)
  }
  private func beginOriginalRemotePlayback(request: RemotePlaybackRequest, item: MediaItem, fromBeginning: Bool) {
    markPlaybackBenchmark("prepareStart")
    stopPlayback(invalidateRequest: false)
    let generation = UUID(); preflightGeneration = generation; preparingPlayback = true
    preflightTask = Task { [weak self] in
      do {
        let prepared = try await OriginalRemoteMedia.prepare(request)
        guard let self, self.preflightGeneration == generation, !Task.isCancelled else { prepared.cancel(); return }
        self.preflightTask = nil; self.preparingPlayback = false
        self.preparationWatchdog?.cancel(); self.preparationWatchdog = nil
        self.markPlaybackBenchmark("prepareComplete")
        self.beginMPVPlayback(url: prepared.url, item: item, fromBeginning: fromBeginning, original: prepared)
      } catch {
        guard let self, self.preflightGeneration == generation, !Task.isCancelled else { return }
        self.stopPlayback(invalidateRequest: false); self.notice = "Original playback failed: " + error.localizedDescription
      }
    }
    watchPlaybackPreparation(generation)
  }
  func beginRemotePlayback(video: RemotePlaybackRequest, audio: RemotePlaybackRequest?, item: MediaItem, indexed useIndex: Bool = false, fromBeginning: Bool = false, moduleContinuation: ModulePlaybackContinuation? = nil) {
    markPlaybackBenchmark("prepareStart")
    stopPlayback(invalidateRequest: false)
    guard preferredEngine != .vlc, preferredEngine != .mpv else {
      notice = "此网络片源需系统引擎，请在设置中选择自动或系统播放"
      return
    }
    let generation = UUID()
    preflightGeneration = generation; preparingPlayback = true
    preflightTask = Task { [weak self] in
      do {
        let indexed = useIndex || (CommandLine.arguments.contains("--ui-smoke") && CommandLine.arguments.contains("--test-indexed-hls"))
        let prepared = try await PreparedRemoteMedia.prepare(video: video, audio: audio, indexed: indexed) { [weak self] resources in
          guard let self, self.preflightGeneration == generation else { return }
          self.pendingRemoteResources = resources
        }
        try Task.checkCancellation()
        guard let self, self.preflightGeneration == generation else { prepared.cancel(); return }
        self.markPlaybackBenchmark("prepareComplete")
        if self.playbackBenchmark != nil {
          let benchmarkID = self.playbackBenchmark?.id
          let statistics = await prepared.preparationStatistics()
          guard self.preflightGeneration == generation, !Task.isCancelled else { prepared.cancel(); return }
          if self.playbackBenchmark?.id == benchmarkID {
            for (key, value) in statistics { self.playbackBenchmark?.metadata["prepare." + key] = String(value) }
          }
        }
        self.preflightTask = nil; self.preparationWatchdog?.cancel(); self.preparationWatchdog = nil
        self.preparingPlayback = false
        self.pendingRemoteResources = []
        self.startSelectedPlayback(url: prepared.primaryURL, item: item, engine: .system, asset: prepared.asset, fromBeginning: fromBeginning, moduleContinuation: moduleContinuation)
        self.remoteMedia = prepared
        if CommandLine.arguments.contains("--ui-smoke") {
          self.smokePlaybackResolution["adapter"] = prepared.indexedHLS == nil ? "composition" : "indexed-hls"
          self.playbackBenchmark?.metadata["playablePreparation"] = prepared.playablePreparation
          if let hls = prepared.indexedHLS { self.smokePlaybackResolution["loopbackPort"] = Int(hls.port) }
        }
        self.playbackSelectionReason = audio == nil ? "系统播放 · 已校验请求头与媒体范围响应" : "系统播放 · 独立音视频轨道"
      } catch {
        guard let self, self.preflightGeneration == generation, !Task.isCancelled else { return }
        self.stopPlayback(invalidateRequest: false)
        self.notice = "网络片源读取失败：" + error.localizedDescription
        if CommandLine.arguments.contains("--ui-smoke"), let issue = error as? RemotePreparationFailure,
          let bytes = try? JSONEncoder().encode(issue.observations), let value = try? JSONSerialization.jsonObject(with: bytes) as? [[String: Any]] {
          self.smokePlaybackFailureDetails = value
        }
      }
    }
    watchPlaybackPreparation(generation)
  }
  private func watchPlaybackPreparation(_ generation: UUID) {
    preparationWatchdog = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(15)) } catch { return }
      guard let self, self.preflightGeneration == generation, self.preparingPlayback else { return }
      let resources = self.pendingRemoteResources
      self.stopPlayback()
      self.notice = "片源读取超时。请检查网络或 macOS 访问提示后重试。"
      if CommandLine.arguments.contains("--ui-smoke") {
        self.smokeTimeoutGeneration = generation
        self.smokePreparationTrace = Task {
          var observations: [RemoteResponseObservation] = []
          for (index, resource) in resources.enumerated() {
            for var observation in await resource.observations() {
              observation.role = index == 0 ? "video" : "audio"; observations.append(observation)
            }
          }
          guard self.smokeTimeoutGeneration == generation,
            let data = try? JSONEncoder().encode(observations), let value = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return }
          self.smokePlaybackFailureDetails = value
        }
      }
    }
  }
  func waitForSmokePreparationTrace() async { await smokePreparationTrace?.value }
  func smokeRemoteStatistics() async -> [String: Int] {
    guard CommandLine.arguments.contains("--ui-smoke") else { return [:] }
    if let originalRemoteMedia {
      let value = await originalRemoteMedia.statistics()
      return ["originalRequests":value.requests,"originalBytes":value.received,"prefixHits":value.prefixHits]
    }
    guard let remoteMedia else { return [:] }
    if let hls = remoteMedia.indexedHLS { return await hls.statistics() }
    return await remoteMedia.preparationStatistics()
  }
  func smokeIndexedAudioDecode() async throws -> [String: Int] {
    guard CommandLine.arguments.contains("--ui-smoke"), let hls = remoteMedia?.indexedHLS else { throw CocoaError(.featureUnsupported) }
    return try await HLSSampleAudioProbe.decode(hls.testAudioSample())
  }
  func hasStandbyLivePlayer(for channelID: String) -> Bool {
    standbyLiveChannelID == channelID && standbyLivePlayer != nil
  }

  func clearStandbyLivePlayer() {
    standbyLiveWarmTask?.cancel()
    standbyLiveWarmTask = nil
    standbyLivePlayer?.pause()
    standbyLivePlayer?.replaceCurrentItem(with: nil)
    standbyLivePlayer = nil
    standbyLiveChannelID = nil
  }

  func prewarmFocusedLiveChannelInDrawer() {
    guard isLiveBroadcastPlayback,
          detailShelf.focusedRegion == .episodes,
          detailShelf.currentEpisodes.indices.contains(detailShelf.focusedEpisodeIndex) else { return }
    let focused = detailShelf.currentEpisodes[detailShelf.focusedEpisodeIndex]
    if focused.source == "mtv.iptv", focused.id != currentMediaID {
      prewarmStandbyLiveChannel(focused, delayMS: 60)
    }
  }

  /// Silently pre-buffers and hardware-decodes a standby live channel on a muted AVPlayer
  /// so selecting it from the right-side channel drawer swaps frames instantaneously (<0.1s).
  func prewarmStandbyLiveChannel(_ item: MediaItem, delayMS: Int = 180) {
    guard isLiveBroadcastPlayback, item.source == "mtv.iptv", item.id != currentMediaID else { return }
    if standbyLiveChannelID == item.id, standbyLivePlayer != nil { return }
    standbyLiveWarmTask?.cancel()
    standbyLiveWarmTask = Task { @MainActor [weak self] in
      if delayMS > 0 {
        try? await Task.sleep(for: .milliseconds(delayMS))
      }
      guard let self, !Task.isCancelled, self.isLiveBroadcastPlayback, self.currentMediaID != item.id else { return }
      let candidates: [URL]
      if let ch = self.iptvChannels.first(where: { $0.id == item.id }), !ch.candidateURLs.isEmpty {
        candidates = ch.candidateURLs
      } else if let raw = item.url ?? item.reference, let u = IPTVPlaylist.isValidSourceURL(raw) {
        candidates = [u]
      } else { return }
      guard let url = await IPTVService.resolvePlayableURL(channelID: item.id, candidates: candidates),
            !Task.isCancelled, self.isLiveBroadcastPlayback, self.currentMediaID != item.id else { return }

      self.standbyLivePlayer?.pause()
      self.standbyLivePlayer?.replaceCurrentItem(with: nil)

      let asset = AVURLAsset(url: url, options: [
        "AVURLAssetHTTPHeaderFieldsKey": [
          "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
        ]
      ])
      let standbyItem = AVPlayerItem(asset: asset)
      standbyItem.preferredForwardBufferDuration = 0.8
      standbyItem.appliesPerFrameHDRDisplayMetadata = true
      let standby = AVPlayer(playerItem: standbyItem)
      standby.automaticallyWaitsToMinimizeStalling = false
      standby.appliesMediaSelectionCriteriaAutomatically = false
      standby.isMuted = true
      standby.volume = 0
      standby.play()
      self.standbyLivePlayer = standby
      self.standbyLiveChannelID = item.id
    }
  }

  /// Instant (<0.1s warm / <0.5s hot) zero-black-screen live TV channel switch.
  /// Promotes an already-decoding muted standby AVPlayer when available; otherwise replaces in-place.
  func switchLiveStreamInPlace(url: URL, item: MediaItem) {
    guard let oldPlayer = player else {
      startDirectStreamPlayback(url: url, item: item, isLive: true)
      return
    }

    if standbyLiveChannelID == item.id, let warm = standbyLivePlayer {
      standbyLiveWarmTask?.cancel()
      standbyLiveWarmTask = nil
      standbyLivePlayer = nil
      standbyLiveChannelID = nil

      if let token = timeObserver {
        oldPlayer.removeTimeObserver(token)
        timeObserver = nil
      }
      observer?.invalidate()
      observer = nil
      if let obs = playbackEndFailureObserver {
        NotificationCenter.default.removeObserver(obs)
        playbackEndFailureObserver = nil
      }
      if let obs = playbackCompletionObserver {
        NotificationCenter.default.removeObserver(obs)
        playbackCompletionObserver = nil
      }
      avAudioBoost.reset()

      if let audioUID = try? AudioOutputHardware.resolve()?.uid {
        warm.audioOutputDeviceUniqueID = audioUID
      }
      warm.isMuted = CommandLine.arguments.contains("--ui-smoke") && !AudioOutputHardware.audibleTest
      applyAVPlayerVolume(warm, gain: effectivePlaybackVolume)
      if let warmItem = warm.currentItem {
        videoPresentation.inspect(warmItem)
        if !CommandLine.arguments.contains("--ui-smoke") {
          avAudioBoost.attach(to: warmItem, player: warm)
        }
        observer = warmItem.observe(\.status, options: [.new, .initial]) { [weak self] observed, _ in
          Task { @MainActor in
            guard let self, self.player?.currentItem === observed else { return }
            if observed.status == .failed {
              self.presentPlaybackInterruption("直播流已中断，请切换其他频道或重试。", failure: true)
            }
          }
        }
      }

      playbackTitle = item.title
      currentMediaID = item.id
      playbackSourceID = item.source
      playbackRetryItem = item
      playbackRetryFromBeginning = true
      playbackInterruption = nil
      playbackCompleted = false
      paused = false
      elapsed = 0
      duration = 0
      notice = nil

      player = warm
      warm.play()
      oldPlayer.pause()
      oldPlayer.replaceCurrentItem(with: nil)
      return
    }

    let asset = AVURLAsset(url: url, options: [
      "AVURLAssetHTTPHeaderFieldsKey": [
        "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
      ]
    ])
    let nextItem = AVPlayerItem(asset: asset)
    nextItem.preferredForwardBufferDuration = 0.8
    nextItem.appliesPerFrameHDRDisplayMetadata = true

    playbackTitle = item.title
    currentMediaID = item.id
    playbackSourceID = item.source
    playbackRetryItem = item
    playbackRetryFromBeginning = true
    playbackInterruption = nil
    playbackCompleted = false
    paused = false
    elapsed = 0
    duration = 0
    notice = nil

    oldPlayer.automaticallyWaitsToMinimizeStalling = false
    oldPlayer.replaceCurrentItem(with: nextItem)
    applyAVPlayerVolume(oldPlayer, gain: effectivePlaybackVolume)
    oldPlayer.play()
  }

  func startSelectedPlayback(
    url: URL, item: MediaItem, engine: PlaybackEngineChoice, asset: AVAsset? = nil, fromBeginning: Bool = false, containerPlan: VLCContainerPlan = .standard, subtitleRestart: SubtitlePlaybackRestart? = nil, moduleContinuation: ModulePlaybackContinuation? = nil
  ) {
    if item.source == "local", currentSMBBoundary != nil {
      do { _ = try currentValidatedSMBShare(currentSMBBoundary) }
      catch { markSMBMountUnavailable(error); notice = error.localizedDescription; return }
    }
    if engine == .mpv {
      beginMPVPlayback(url:url,item:item,fromBeginning:fromBeginning,subtitleRestart:subtitleRestart)
      return
    }
    if engine == .vlc {
      guard VLCPlaybackEngine.isAvailable else {
        notice = "当前片源选择了通用播放，但此构建没有包含该引擎。"
        return
      }
      beginVLCPlayback(url: url, item: item, fromBeginning: fromBeginning, containerPlan: containerPlan, subtitleRestart: subtitleRestart, moduleContinuation: moduleContinuation)
      return
    }
    stopPlayback(invalidateRequest: false)
    localSubtitleContext = makeSubtitleContext(url: url, item: item)
    modulePlaybackContinuation = moduleContinuation
    nextEpisodePlan = moduleContinuation?.value.plan(currentID: item.id) ?? EpisodeContinuation.plan(current: item, files: library)
    playbackTitle = item.title
    playbackState = "正在读取媒体…"
    currentMediaID = item.id
    lastSavedSecond = 0
    let qualityResume = Self.qualitySupportedSources.contains(item.source) && pendingQualityResume?.itemID == item.id ? pendingQualityResume : nil
    pendingQualityResume = nil
    let savedPosition = qualityResume?.position ?? (fromBeginning ? 0 : (resumeStore.record(for: item.id, source: item.source)?.resumablePosition ?? 0))
    protectsUnverifiedResume = savedPosition > 0
    systemResumeAttempted = false
    let avItem = asset.map { AVPlayerItem(asset: $0) } ?? AVPlayerItem(url: url)
    if CommandLine.arguments.contains("--ui-smoke"), let option = CommandLine.arguments.firstIndex(of: "--test-forward-buffer-seconds"),
      option + 1 < CommandLine.arguments.count, let seconds = Double(CommandLine.arguments[option + 1]),
      seconds.isFinite, (0...120).contains(seconds) { avItem.preferredForwardBufferDuration = seconds }
    avItem.appliesPerFrameHDRDisplayMetadata = true
    videoPresentation.inspect(avItem)
    let avPlayer = AVPlayer(playerItem: avItem)
    avPlayer.appliesMediaSelectionCriteriaAutomatically = false
    do { avPlayer.audioOutputDeviceUniqueID = try AudioOutputHardware.resolve()?.uid }
    catch { notice = error.localizedDescription; return }
    avPlayer.isMuted = CommandLine.arguments.contains("--ui-smoke") && !AudioOutputHardware.audibleTest
    applyAVPlayerVolume(avPlayer, gain: effectivePlaybackVolume)
    if !CommandLine.arguments.contains("--ui-smoke") {
      avAudioBoost.attach(to: avItem, player: avPlayer)
    }
    if CommandLine.arguments.contains("--ui-smoke") {
      avPlayer.volume = AudioOutputHardware.audibleTest ? 0.1 : 0
      let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
      ])
      avItem.add(output)
      testVideoOutput = output
    }
    player = avPlayer
    if let benchmarkID = playbackBenchmark?.id {
      benchmarkTimeObserver = avPlayer.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self, weak avPlayer] value, _ in
        let state = value.timeControlStatus
        Task { @MainActor in
          guard let self, let avPlayer, self.player === avPlayer, self.playbackBenchmark?.id == benchmarkID else { return }
          if state == .playing { self.markPlaybackBenchmark("timelinePlaying") }
          if state == .waitingToPlayAtSpecifiedRate, self.playbackBenchmark?.milestonesMS["timelinePlaying"] != nil {
            self.markPlaybackBenchmark("firstRebuffer")
          }
        }
      }
    }
    playbackSourceID = item.source
    playbackRetryItem = item
    playbackRetryFromBeginning = fromBeginning
    beginHistoryForPlayback(item)
    playbackEndFailureObserver = NotificationCenter.default.addObserver(
      forName: .AVPlayerItemFailedToPlayToEndTime, object: avItem, queue: .main
    ) { [weak self, weak avItem] _ in
      Task { @MainActor in
        guard let self, let avItem, self.player?.currentItem === avItem else { return }
        if self.attemptRemoteStreamRecovery(for: avItem) { return }
        self.presentPlaybackInterruption("播放已中断。可以重新播放，或返回选择其他内容。", failure: true)
      }
    }
    playbackCompletionObserver = NotificationCenter.default.addObserver(
      forName: .AVPlayerItemDidPlayToEndTime, object: avItem, queue: .main
    ) { [weak self, weak avItem] _ in
      Task { @MainActor in
        guard let self, let avItem, self.player?.currentItem === avItem else { return }
        self.markPlaybackCompleted()
      }
    }
    paused = qualityResume?.paused ?? false
    elapsed = 0
    duration = 0
    playerButton = 1
    playerControlsVisible = true
    observer = avItem.observe(\.status, options: [.new, .initial]) { [weak self] item, _ in
      Task { @MainActor in
        guard let self, self.player?.currentItem === item else { return }
        switch item.status {
        case .failed:
          if self.attemptRemoteStreamRecovery(for: item) { return }
          self.presentPlaybackInterruption("播放已中断。可以重新播放，或返回选择其他内容。", failure: true)
        case .readyToPlay:
          self.markPlaybackBenchmark("itemReady")
          self.playbackState = "AVFoundation · 未验证 HDR / Dolby 输出"
          self.showPlayerControls()
          self.duration = item.duration.seconds.isFinite ? item.duration.seconds : 0
          if savedPosition > 0, !self.systemResumeAttempted {
            self.systemResumeAttempted = true
            guard qualityResume != nil ? (self.duration > 0 && savedPosition < self.duration - 0.25) : (self.duration > 30 && savedPosition < self.duration - 15) else {
              avPlayer.pause(); self.paused = true
              self.presentPlaybackInterruption("片源长度已变化或尚不能定位，请返回后选择从头播放。原进度已保留。", failure: true)
              return
            }
            let restored = await avPlayer.seek(to: CMTime(seconds: savedPosition, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
            guard self.player === avPlayer, self.player?.currentItem === item else { return }
            guard restored, abs(avPlayer.currentTime().seconds - savedPosition) <= 2 else {
              avPlayer.pause(); self.paused = true
              self.presentPlaybackInterruption("未能恢复上次位置，请返回后选择从头播放。原进度已保留。", failure: true)
              return
            }
            self.protectsUnverifiedResume = false
            self.elapsed = avPlayer.currentTime().seconds
          }
          if let qualityResume {
            self.paused = qualityResume.paused
            if qualityResume.paused { avPlayer.pause() } else { avPlayer.rate = self.playbackRate }
          }
          if let group = try? await item.asset.loadMediaSelectionGroup(for: .audible),
            self.player?.currentItem === item, !self.hasUserAudioChoice {
            let main = group.options.filter { $0.isPlayable && !AudioTrackPreference.isCommentary($0.displayName)
              && !$0.hasMediaCharacteristic(.describesVideoForAccessibility) }
            let original = main.first { AudioTrackPreference.isOriginal($0.displayName) }
            let selected = original ?? group.defaultOption.flatMap { main.contains($0) ? $0 : nil } ?? main.first
            if let selected { item.select(selected,in:group) }
          }
          // Subtitle language is independent of the main/original audio choice.
          if let group = try? await item.asset.loadMediaSelectionGroup(for: .legible),
            self.player?.currentItem === item, !self.hasUserSubtitleChoice
          {
            let options = group.options
            let index = SubtitlePreference.preferredIndex(languages: options.map { $0.extendedLanguageTag ?? $0.locale?.identifier }, titles: options.map(\.displayName))
            item.select(index.map { options[$0] }, in: group)
          }
          self.prepareAutomaticLocalSubtitle()
        default: break
        }
      }
    }
    timeObserver = avPlayer.addPeriodicTimeObserver(
      forInterval: CMTime(seconds: 1, preferredTimescale: 600), queue: .main
    ) { [weak self, weak avPlayer] time in
      Task { @MainActor in
        guard let self, let avPlayer, self.player === avPlayer else { return }
        let position = avPlayer.currentTime().seconds
        if position.isFinite, position >= 0 { self.elapsed = position }
        if let length = avPlayer.currentItem?.duration.seconds, length.isFinite, length > 0 { self.duration = length }
        if Int(self.elapsed) / 10 != self.lastSavedSecond / 10 {
          self.saveProgress()
          self.lastSavedSecond = Int(self.elapsed)
        }
      }
    }
    avPlayer.defaultRate = playbackRate
    if qualityResume == nil { avPlayer.playImmediately(atRate: playbackRate) }
    markPlaybackBenchmark("playRequested")
    playbackHealthTask = Task { @MainActor [weak self, weak avPlayer, weak avItem] in
      while !Task.isCancelled {
        do { try await Task.sleep(for: .seconds(1)) } catch { return }
        guard let self, let avPlayer, let avItem, self.player === avPlayer, avPlayer.currentItem === avItem else { return }
        self.observePlaybackProgress(player: avPlayer, item: avItem)
      }
    }
    playbackWatchdog = Task { @MainActor [weak self, weak avItem] in
      do { try await Task.sleep(for: .seconds(20)) } catch { return }
      guard let self, let avItem, self.player?.currentItem === avItem, avItem.status == .unknown
      else { return }
      avPlayer.pause()
      self.paused = true
      self.presentPlaybackInterruption("媒体读取超时。请检查来源连接、文件格式，以及 macOS 是否正在等待访问权限。", failure: true)
    }
  }
  private func observePlaybackProgress(player: AVPlayer, item: AVPlayerItem) {
    guard !playbackInterruptionIsFailure else { return }
    let position = player.currentTime().seconds
    let length = item.duration.seconds
    let ended = length.isFinite && length > 0 && position >= length - 0.5
    let stalled = playbackProgress.stalled(now: ProcessInfo.processInfo.systemUptime, position: position,
      wantsPlayback: !paused, ready: item.status == .readyToPlay, ended: ended)
    if stalled { presentPlaybackInterruption("播放暂时停住了，正在等待媒体。恢复后会自动继续；也可以重新播放。", failure: false) }
    else if playbackInterruption != nil { playbackInterruption = nil; showPlayerControls() }
  }
  private func attemptRemoteStreamRecovery(for avItem: AVPlayerItem) -> Bool {
    guard !CommandLine.arguments.contains("--ui-smoke"),
      let retryItem = playbackRetryItem,
      retryItem.source != "local" else { return false }
    let itemTime = avItem.currentTime().seconds
    let resumeAt = max(elapsed, itemTime.isFinite ? itemTime : 0)
    let now = ProcessInfo.processInfo.systemUptime
    guard resumeAt > 1,
      lastRemoteStreamRecoveryID != retryItem.id || now - lastRemoteStreamRecoveryAt > 45
    else { return false }
    lastRemoteStreamRecoveryID = retryItem.id
    lastRemoteStreamRecoveryAt = now
    saveProgress()
    let wasPaused = paused
    stopPlayback(invalidateRequest: false)
    if retryItem.source == "mtv.bilibili" {
      pendingQualityResume = PlaybackQualityResume(itemID: retryItem.id, position: resumeAt, paused: wasPaused)
    }
    showToast(L("网络波动，正在自动重连…"))
    play(retryItem, fromBeginning: false, switchingVideo: true)
    return true
  }
  private func presentPlaybackInterruption(_ message: String, failure: Bool) {
    playbackCompleted = false; episodeChoices = nil
    playbackTracks.close(notify: false)
    if playbackInterruption == nil { playbackInterruptionButton = 0 }
    playbackInterruptionIsFailure = failure
    playbackInterruption = message
    controlsTask?.cancel()
    playerControlsVisible = true
  }
  func playbackInterruptionCommand(_ index: Int) {
    guard playbackInterruption != nil else { return }
    if index == 0, let item = playbackRetryItem {
      // Resolve the original module reference again; never retain a signed URL for retry.
      let fromBeginning = playbackRetryFromBeginning
      stopPlayback()
      notice = nil
      play(item, fromBeginning: fromBeginning)
    } else { stopPlayback() }
  }
  func libraryCardProgress(for item: MediaItem) -> Double? {
    guard item.source == "local", !item.isFolder else { return nil }
    var bestRecord = resumeStore.record(for: item.id, source: item.source)
    if item.isLibraryCollection {
      var visited = Set<String>([item.id])
      var stack = libraryCatalog.children[item.id] ?? []
      while let current = stack.popLast() {
        guard visited.insert(current.id).inserted else { continue }
        if let rec = resumeStore.record(for: current.id, source: current.source) {
          if let existing = bestRecord {
            if (rec.updatedAt ?? .distantPast) > (existing.updatedAt ?? .distantPast) { bestRecord = rec }
          } else {
            bestRecord = rec
          }
        }
        if current.isLibraryCollection, let nested = libraryCatalog.children[current.id] {
          stack.append(contentsOf: nested)
        }
      }
    }
    guard let record = bestRecord, let duration = record.duration, duration > 0, record.resumablePosition > 0 else { return nil }
    let ratio = record.position / duration
    guard ratio > 0.01 && ratio < 0.98 else { return nil }
    return min(1, max(0, ratio))
  }
  private func lastWatchedAt(for item: MediaItem) -> Date? {
    var latest = resumeStore.record(for: item.id, source: item.source)?.updatedAt
    guard item.isLibraryCollection else { return latest }
    var visited = Set<String>([item.id])
    var stack = libraryCatalog.children[item.id] ?? []
    while let current = stack.popLast() {
      guard visited.insert(current.id).inserted else { continue }
      if let date = resumeStore.record(for: current.id, source: current.source)?.updatedAt {
        if let existing = latest {
          if date > existing { latest = date }
        } else {
          latest = date
        }
      }
      if current.isLibraryCollection, let nested = libraryCatalog.children[current.id] {
        stack.append(contentsOf: nested)
      }
    }
    return latest
  }
  func saveProgress() {
    guard !protectsUnverifiedResume else { return }
    if let id = currentMediaID, let source = playbackSourceID {
      let position = playbackCompleted && duration > 0 ? duration : (player?.currentTime().seconds ?? vlcEngine?.latest?.elapsed ?? elapsed)
      let length = playbackCompleted && duration > 0 ? duration : (player?.currentItem?.duration.seconds ?? duration)
      resumeStore.save(position, for: id, source: source, duration: length)
      if source == "local" { rootBrowseCache = nil }
      continueWatching.saved()
    }
  }
  private func markPlaybackCompleted() {
    guard !playbackCompleted, playbackInterruption == nil, !protectsUnverifiedResume else { return }
    playbackCompleted = true; paused = true
    controlsTask?.cancel(); playerControlsVisible = false
    playbackTracks.close(notify: false); videoPresentation.close()
    if duration.isFinite && duration > 0 { elapsed = duration }
    saveProgress()
    let request = playbackRequestID
    Task { [weak self] in
      guard let self, self.playbackRequestID == request, self.playbackCompleted else { return }
      if self.loadingNextVideo { return }
      if self.hasNextVideo { self.stepVideo(1) }
      else { self.returnAfterPlayback() }
    }
  }
  private func returnAfterPlayback() {
    stopPlayback()
    closeHistoryDetail()
  }
  private func refreshNextEpisodePlan() {
    if let context = modulePlaybackContinuation { nextEpisodePlan = context.value.plan(currentID: context.currentID) }
    else { nextEpisodePlan = playbackRetryItem.flatMap { EpisodeContinuation.plan(current: $0, files: library) } }
    if !playerControlIndices.contains(playerButton) { playerButton = 1 }
  }
  func requestNextEpisode() {
    if modulePlaybackContinuation != nil { requestModuleContinuation(); return }
    guard let current = playbackRetryItem, let plan = EpisodeContinuation.plan(current: current, files: library) else {
      nextEpisodePlan = nil; notice = "后续剧集资料已变化，请返回选集。"; return
    }
    nextEpisodePlan = plan
    if plan.candidates.count == 1 && plan.message.isEmpty { openNextEpisode(plan.candidates[0]); return }
    controlsTask?.cancel(); episodeChoiceIndex = 0; episodeChoices = plan
  }
  func cancelCheckingModuleContinuation() {
    moduleContinuationGeneration = UUID(); moduleContinuationTask?.cancel(); moduleContinuationTask = nil
    checkingModuleContinuation = false; showPlayerControls()
  }
  private func requestModuleContinuation(expected: String? = nil) {
    guard !foregroundLoading, !preparingPlayback, !checkingModuleContinuation, let context = modulePlaybackContinuation else { return }
    guard let plugin = plugins.first(where: { $0.id == context.pluginID }), plugin.isAvailable,
      plugin.manifest.version == context.version, plugin.directory == context.directory,
      plugin.manifest.capabilities.contains("continuation") else { notice = "播放模块已发生变化，请返回重新选集。"; return }
    let attempt = UUID(); moduleContinuationGeneration = attempt
    let expectedTarget = expected ?? context.value.next?.reference
    episodeChoices = nil; controlsTask?.cancel(); checkingModuleContinuation = true
    moduleContinuationTask = Task {
      do {
        let data = try await PluginClient.execute(plugin, action: "continuation", input: ["reference": context.value.currentReference,
          "collection": context.value.collectionReference], sessionAccess: context.sessionAccess)
        guard !Task.isCancelled, moduleContinuationGeneration == attempt, modulePlaybackContinuation?.token == context.token,
          playbackRetryItem?.id == context.currentID, playbackSourceID == context.pluginID, playbackPresented else { return }
        let fresh = try JSONDecoder().decode(PluginContinuation.self, from: data).validated(manifest: plugin.manifest,
          currentID: context.currentID, expectedCurrent: context.value.currentReference, expectedCollection: context.value.collectionReference)
        modulePlaybackContinuation?.value = fresh; checkingModuleContinuation = false; refreshNextEpisodePlan()
        guard var next = fresh.next else { notice = "当前选集列表中已没有后续内容。"; return }
        if next.reference != expectedTarget {
          episodeChoices = fresh.plan(currentID: context.currentID, message: "选集列表已更新，请确认要继续的内容。")
          episodeChoiceIndex = 0; return
        }
        if modulePath.last?.reference != fresh.collectionReference { next.collectionReference = fresh.collectionReference }
        detail = next; detailAction = 0
        if let index = online.firstIndex(where: { $0.id == next.id }), modulePath.last?.reference == fresh.collectionReference {
          focus.select(row: 2 + index / gridColumns, column: index % gridColumns)
        }
        play(next, sessionAccessOverride: context.sessionAccess)
      } catch {
        guard !Task.isCancelled, moduleContinuationGeneration == attempt, modulePlaybackContinuation?.token == context.token else { return }
        checkingModuleContinuation = false; notice = "无法核对后续内容：" + error.localizedDescription
      }
    }
  }
  func dismissEpisodeChoices() { episodeChoices = nil; showPlayerControls() }
  func activateEpisodeChoice() {
    guard let plan = episodeChoices else { return }
    guard plan.candidates.indices.contains(episodeChoiceIndex) else { dismissEpisodeChoices(); return }
    openNextEpisode(plan.candidates[episodeChoiceIndex])
  }
  private func openNextEpisode(_ target: MediaItem) {
    if modulePlaybackContinuation != nil { requestModuleContinuation(expected: target.reference); return }
    refreshNextEpisodePlan()
    guard let fresh = nextEpisodePlan, let item = fresh.candidates.first(where: { $0.id == target.id }) else {
      episodeChoices = nil; notice = "下一集条目已变化，请返回选集。"; return
    }
    episodeChoices = nil
    detail = item; detailAction = 0
    if section == .library, libraryPath.count == 2,
      let identity = LibraryCatalog.seriesIdentity(item), libraryPath[0].id == "mtv:series:" + identity,
      let season = item.localMetadata?.season, let seasons = libraryCatalog.children[libraryPath[0].id],
      let index = seasons.firstIndex(where: { $0.id == libraryPath[0].id + "\nseason:\(season)" }) {
      libraryPath[1] = seasons[index]
      if libraryHistory.count == 2 { libraryHistory[1] = LibraryPosition(section: .library, query: "", row: 2 + index / 4, column: index % 4) }
    }
    if section == .library, let index = currentLibraryItems.firstIndex(where: { $0.id == item.id }) {
      focus.select(row: 2 + index / gridColumns, column: index % gridColumns)
    }
    play(item)
  }
  func stopPlayback(invalidateRequest: Bool = true) {
    clearStandbyLivePlayer()
    nativeMedia.close()
    mediaSessionConsent = nil
    cancelPlayerScrub()
    automaticSubtitleTask?.cancel(); automaticSubtitleTask = nil
    documentationPlayerBackdrop = nil
    avAudioBoost.reset()
    playbackVolumeVisible = false
    playbackSpeedVisible = false
    playerVolumeHUDVisible = false; playerVolumeHUDTask?.cancel(); playerVolumeHUDTask = nil
    playerSeekHUD = nil; playerSeekHUDTask?.cancel(); playerSeekHUDTask = nil
    moduleContinuationGeneration = UUID(); moduleContinuationTask?.cancel(); moduleContinuationTask = nil
    checkingModuleContinuation = false; modulePlaybackContinuation = nil
    if invalidateRequest, playbackResolveTask != nil { playbackResolveTask?.cancel(); playbackResolveTask = nil; loading = false }
    nextEpisodePlan = nil; episodeChoices = nil
    playbackTracks.close(notify: false)
    localSubtitleContext = nil
    hasUserSubtitleChoice = false
    hasUserAudioChoice = false
    playbackHealthTask?.cancel(); playbackHealthTask = nil
    playbackProgress.reset()
    playbackInterruption = nil; playbackInterruptionIsFailure = false; playbackRetryItem = nil; playbackRetryFromBeginning = false
    for resource in pendingRemoteResources { resource.cancel() }
    pendingRemoteResources = []
    remoteMedia?.cancel()
    remoteMedia = nil
    originalRemoteMedia?.cancel(); originalRemoteMedia = nil
    videoPresentation.reset()
    preflightGeneration = UUID()
    preflightTask?.cancel()
    preflightTask = nil
    preparationWatchdog?.cancel()
    preparationWatchdog = nil
    preparingPlayback = false
    if invalidateRequest { playbackRequestID = UUID(); pendingQualityResume = nil }
    playbackQualityVisible = false
    playbackEpisodesVisible = false
    saveProgress()
    playbackCompleted = false
    player?.currentItem?.cancelPendingSeeks()
    benchmarkTimeObserver = nil
    player?.pause()
    if let engine = mpvEngine {
      engine.stop(); retiringMPV.append(engine)
      Task { [weak self] in await engine.waitUntilStopped(); self?.retiringMPV.removeAll { $0 === engine } }
    }
    mpvEngine = nil
    if let engine = vlcEngine {
      engine.stop()
      retiringVLC.append(engine)
      Task { [weak self] in
        await engine.waitUntilStopped()
        self?.retiringVLC.removeAll { $0 === engine }
      }
    }
    vlcEngine = nil
    playbackWatchdog?.cancel()
    playbackWatchdog = nil
    controlsTask?.cancel()
    controlsTask = nil
    playerControlsVisible = true
    if let timeObserver, let player { player.removeTimeObserver(timeObserver) }
    timeObserver = nil
    observer = nil
    if let playbackEndFailureObserver { NotificationCenter.default.removeObserver(playbackEndFailureObserver) }
    playbackEndFailureObserver = nil
    if let playbackCompletionObserver { NotificationCenter.default.removeObserver(playbackCompletionObserver) }
    playbackCompletionObserver = nil
    player = nil
    currentMediaID = nil
    continueWatching.end()
    playbackSourceID = nil
    protectsUnverifiedResume = false
    testVideoOutput = nil
  }
  func testDecodedFrame() -> CGImage? {
    guard let output = testVideoOutput, let player,
      let buffer = output.copyPixelBuffer(
        forItemTime: player.currentTime(), itemTimeForDisplay: nil)
    else { return nil }
    let image = CIImage(cvPixelBuffer: buffer)
    return CIContext().createCGImage(image, from: image.extent)
  }
  func smokeDecodedPixelsAvailable() -> Bool {
    guard CommandLine.arguments.contains("--ui-smoke"), let output = testVideoOutput, let player else { return false }
    return output.hasNewPixelBuffer(forItemTime: player.currentTime())
  }
  func smokeDecodedFrameObservation() -> PlaybackFrameObservation? {
    guard CommandLine.arguments.contains("--ui-smoke"), let output = testVideoOutput, let player else { return nil }
    let time = player.currentTime()
    let fresh = output.hasNewPixelBuffer(forItemTime: time)
    var shown = CMTime.invalid
    guard let buffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: &shown) else { return nil }
    return PlaybackFrameObservation(width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer),
      presentationTime: shown.seconds.isFinite ? shown.seconds : nil, fresh: fresh)
  }
  func playerCommand(_ index: Int) {
    if index == 1, !playerControlsVisible { playerButton = 1 }
    cancelPlayerScrub()
    if index == 11 { presentPlaybackQuality(); return }
    if index == 12, playbackPresented, hasInPlayerEpisodes {
      controlsTask?.cancel()
      detailShelf.focusPlayingEpisode(playingItem)
      playbackEpisodesVisible = true
      return
    }
    if index == 9, playbackPresented { controlsTask?.cancel(); playbackVolumeVisible = true; playbackVolumeSelection = 1; return }
    if index == 8, playbackPresented {
      controlsTask?.cancel(); playbackSpeedVisible = true
      playbackSpeedIndex = playbackRates.firstIndex(of: playbackRate) ?? 1
      return
    }
    if index == 7 || index == 10 { stepVideo(index == 7 ? 1 : -1); return }
    if (index == 3 || index == 4), playbackPresented {
      controlsTask?.cancel(); videoPresentation.close()
      openPlaybackTracks(index == 4 ? .subtitles : .audio)
      return
    }
    if index == 6, playbackPresented {
      playbackTracks.close(notify: false)
      controlsTask?.cancel()
      videoPresentation.present(systemEngine: player != nil)
      return
    }
    if let engine = mpvEngine {
      switch index {
      case 0: protectsUnverifiedResume = false; engine.seek(max(0,elapsed - 10))
      case 1: paused.toggle(); engine.pause(paused)
      case 2: protectsUnverifiedResume = false; engine.seek(duration > 0 ? min(max(0,duration - 0.25),elapsed + 10):elapsed + 10)
      default: stopPlayback()
      }
      showPlayerControls(); return
    }
    if let engine = vlcEngine {
      switch index {
      case 0: protectsUnverifiedResume = false; engine.seek(max(0, elapsed - 10))
      case 1:
        paused.toggle()
        engine.pause(paused)
      case 2: protectsUnverifiedResume = false; engine.seek(duration > 0 ? min(max(0, duration - 0.25), elapsed + 10) : elapsed + 10)
      default: stopPlayback()
      }
      showPlayerControls()
      return
    }
    guard let player else { return }
    switch index {
    case 0: player.seek(to: CMTime(seconds: max(0, elapsed - 10), preferredTimescale: 600))
    case 1:
      if duration > 0 && elapsed >= duration - 0.5 {
        player.seek(to: .zero)
        player.playImmediately(atRate: playbackRate)
        paused = false
      } else {
        if paused { player.playImmediately(atRate: playbackRate) } else { player.pause() }
        paused.toggle()
      }
    case 2:
      player.seek(
        to: CMTime(
          seconds: duration > 0 ? min(max(0, duration - 0.25), elapsed + 10) : elapsed + 10,
          preferredTimescale: 600))
    default: stopPlayback()
    }
    showPlayerControls()
  }
  @discardableResult func seekFromTimeline(_ requested: Double, revealControls: Bool = true) -> Bool {
    guard playbackPresented, let target = PlaybackTimeline.target(requested, duration: duration) else { return false }
    protectsUnverifiedResume = false
    let ticket = UUID(); playerSeekTicket = ticket; playerSeekPreview = target
    if let engine = mpvEngine { engine.seek(target) }
    else if let engine = vlcEngine { engine.seek(target) }
    else if let player {
      player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self, weak player] _ in
        Task { @MainActor in
          guard let self, let player, self.player === player else { return }
          // Opening a menu may cancel a preview ticket after the native seek
          // completed. Always reflect the current native clock; only the matching
          // ticket may clear its own preview. Never assign an old target value.
          let actual = player.currentTime().seconds
          if actual.isFinite { self.elapsed = actual }
          if self.playerSeekTicket == ticket { self.playerSeekPreview = nil; self.playerSeekTicket = nil }
        }
      }
    } else { cancelPlayerScrub(); return false }
    playerSeekPreviewTask?.cancel()
    playerSeekPreviewTask = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(2)) } catch { return }
      guard let self, self.playerSeekTicket == ticket else { return }
      self.playerSeekPreview = nil; self.playerSeekTicket = nil
    }
    if revealControls { showPlayerControls() }
    return true
  }
  func quickSeekPlayback(by delta: Double) {
    guard playbackPresented, !playbackCompleted, playbackInterruption == nil else { return }
    let base = playerSeekPreview ?? elapsed
    guard let target = PlaybackTimeline.target(base + delta, duration: duration) else { return }
    _ = seekFromTimeline(target, revealControls: false)
    let secs = Int(abs(delta).rounded())
    let label = secs >= 60 && secs % 60 == 0 ? "\(secs / 60)m" : "\(secs)s"
    playerSeekHUD = delta < 0 ? "↺ \(label)" : "↻ \(label)"
    playerSeekHUDTask?.cancel()
    playerSeekHUDTask = Task { @MainActor [weak self] in
      do { try await Task.sleep(for: .milliseconds(1100)) } catch { return }
      self?.playerSeekHUD = nil
    }
  }
  func adjustPlaybackVolumeWithHUD(_ delta: Float) {
    adjustPlaybackVolume(delta)
    playerVolumeHUDVisible = true
    playerVolumeHUDTask?.cancel()
    playerVolumeHUDTask = Task { @MainActor [weak self] in
      do { try await Task.sleep(for: .milliseconds(1500)) } catch { return }
      self?.playerVolumeHUDVisible = false
    }
  }
  func showPlayerControls() {
    guard playbackPresented else { return }
    controlsTask?.cancel()
    playerControlsVisible = true
    guard !paused, !playbackCompleted, !playerTimelineFocused, playerScrub == nil, playbackInterruption == nil, !playbackTracks.isPresented, !playbackSpeedVisible, !playbackVolumeVisible, !playbackQualityVisible else { return }
    controlsTask = Task { @MainActor [weak self] in
      do { try await Task.sleep(for: .seconds(5)) } catch { return }
      guard let self, self.playbackPresented, !self.paused, self.playerScrub == nil, !self.videoPresentation.isPresented, !self.playbackTracks.isPresented else { return }
      self.playerControlsVisible = false
    }
  }
  func selectEngine(_ choice: PlaybackEngineChoice) {
    guard CommandLine.arguments.contains("--ui-smoke") else { return }
    if preparingPlayback { stopPlayback() }
    guard choice != .vlc || VLCPlaybackEngine.isAvailable else {
      notice = "此构建未包含通用引擎，尚不能选择。"
      return
    }
    guard choice != .mpv || MPVPlaybackEngine.isAvailable else { notice = "此构建尚未包含MPV播放组件"; return }
    preferredEngine = choice
    enginePickerVisible = false
    audioOutputVisible = false
    if !CommandLine.arguments.contains("--ui-smoke") {
      UserDefaults.standard.set(choice.rawValue, forKey: "playbackEngine")
    }
  }
  func prepareForTermination() -> Bool {
    libraryMaintenance.stop()
    watchlist.cancelEnrichment()
    sourceSwitchID = UUID()
    networkPath.stop()
    networkRecovery.deactivate()
    libraryCommitTask?.cancel()
    sourceNeedsSetup = false
    sourceSetup.close()
    savedSources.close()
    pluginManager.close(); pluginFolders.close(); romFolders.close()
    libraryOverview.close()
    libraryBrowser.close()
    libraryScanID = UUID()
    libraryScanWorker?.cancel()
    libraryScanTimeout?.cancel()
    localFolders.close()
    automaticMetadata.close()
    metadata.close()
    smb.close()
    login.close(reload: false)
    loadTask?.cancel()
    moduleGeneration = UUID()
    playbackRequestID = UUID()
    saveProgress()
    stopPlayback()
    return !retiringVLC.isEmpty || !retiringMPV.isEmpty || savingSource || pluginManager.hasPendingMutation || continueWatching.recoveryBusy
  }
  func waitForPlaybackShutdown() async {
    await continueWatching.waitForRecovery()
    await pluginManager.waitForPendingChanges()
    await savedSources.waitForPendingChanges()
    await smb.waitForPendingSaves()
    await sourceSaveTask?.value
    let engines = retiringVLC
    for engine in engines { await engine.waitUntilStopped() }
    let mpvEngines = retiringMPV
    for engine in mpvEngines { await engine.waitUntilStopped() }
    let reports = await SMBMountClient.retire(activeSMBShares, deadline: 2)
    let removed = Set(reports.filter { $0.outcome == "removed" }.map(\.mountID))
    activeSMBShares.removeAll { removed.contains($0.mount.lastPathComponent) }
    if !reports.isEmpty {
      launchLog.notice("SMB quit retirement; requested=\(reports.count) removed=\(removed.count)")
    }
    let preservesPrivateScope = CommandLine.arguments.contains("--ui-smoke") && CommandLine.arguments.contains("--history-test-scope")
      && (CommandLine.arguments.contains("--history-cold-write") || CommandLine.arguments.contains("--watchlist-cold-write"))
    if !preservesPrivateScope {
      resumeStore.removeTestDomain()
    }
  }
  private func beginMPVPlayback(url: URL,item: MediaItem,fromBeginning: Bool,subtitleRestart: SubtitlePlaybackRestart? = nil, original: OriginalRemoteMedia? = nil) {
    guard MPVPlaybackEngine.isAvailable, url.isFileURL || original?.url == url else { notice = "此片源需要本地MPV播放组件"; return }
    stopPlayback(invalidateRequest:false)
    originalRemoteMedia = original
    localSubtitleContext = url.isFileURL ? makeSubtitleContext(url:url,item:item) : nil
    nextEpisodePlan = EpisodeContinuation.plan(current:item,files:library)
    playbackTitle = item.title; playbackState = "正在打开影片…"
    currentMediaID = item.id; playbackSourceID = item.source
    playbackRetryItem = item; playbackRetryFromBeginning = fromBeginning
    let saved = subtitleRestart?.position ?? (fromBeginning ? 0:(resumeStore.record(for:item.id,source:item.source)?.resumablePosition ?? 0))
    protectsUnverifiedResume = saved > 0; elapsed = 0; duration = 0; paused = subtitleRestart?.paused ?? false
    hasUserSubtitleChoice = subtitleRestart?.userSubtitleChoice == true
    playerButton = 1; playerControlsVisible = true; lastSavedSecond = 0
    beginHistoryForPlayback(item)
    let engine = MPVPlaybackEngine()
    var restored = saved == 0
    var controlsReady = false
    engine.onUpdate = { [weak self,weak engine] value in
      guard let self,let engine,self.mpvEngine === engine else { return }
      self.elapsed = value.elapsed
      if value.duration > 0 { self.duration = value.duration }
      self.paused = value.paused || value.ended
      if value.buffering, self.playbackBenchmark?.milestonesMS["renderReady"] != nil { self.markPlaybackBenchmark("firstRebuffer") }
      if value.vo == "gpu-next", value.frames > 0, value.width > 0, !value.seeking, !value.buffering {
        self.markPlaybackBenchmark("nativeVideoParametersReady")
        if !value.paused && value.elapsed > 0 { self.markPlaybackBenchmark("timelinePlaying") }
        if !controlsReady { controlsReady = true; self.showPlayerControls() }
        if subtitleRestart == nil { self.prepareAutomaticLocalSubtitle() }
        self.playbackState = value.matrix == "dolbyvision" ? "杜比兼容播放 · MPV":"MPV播放"
        if !restored {
          restored = true
          if (subtitleRestart == nil && (value.duration <= 30 || saved >= value.duration - 15)) || abs(value.elapsed - saved) > 2 {
            engine.pause(true)
            self.presentPlaybackInterruption("未能准确恢复上次位置，原进度已保留。可选择从头播放。",failure:true)
          } else { self.protectsUnverifiedResume = false }
        }
      }
      if value.ended { self.markPlaybackCompleted() }
      if Int(value.elapsed) / 10 != self.lastSavedSecond / 10 {
        self.saveProgress(); self.lastSavedSecond = Int(value.elapsed)
      }
    }
    engine.onError = { [weak self,weak engine] message in
      guard let self,let engine,self.mpvEngine === engine else { return }
      self.stopPlayback(); self.notice = "影片未能打开：" + message
    }
    engine.onClose = { [weak self,weak engine] in
      if let self,let engine,self.mpvEngine === engine { self.stopPlayback() }
    }
    mpvEngine = engine
    markPlaybackBenchmark("playRequested")
    engine.start(url:url,position:saved,rate:playbackRate,volume:effectivePlaybackVolume,model:self,
      initiallyPaused:subtitleRestart?.paused ?? false,initialSubtitle:subtitleRestart?.subtitle,ownedLoopbackURL:original?.url)
  }
  private func beginVLCPlayback(url: URL, item: MediaItem, fromBeginning: Bool = false, containerPlan: VLCContainerPlan = .standard, subtitleRestart: SubtitlePlaybackRestart? = nil, moduleContinuation: ModulePlaybackContinuation? = nil) {
    stopPlayback(invalidateRequest: false)
    localSubtitleContext = makeSubtitleContext(url: url, item: item)
    modulePlaybackContinuation = moduleContinuation
    nextEpisodePlan = moduleContinuation?.value.plan(currentID: item.id) ?? EpisodeContinuation.plan(current: item, files: library)
    playbackTitle = item.title
    playbackState = "正在打开通用播放引擎…"
    currentMediaID = item.id
    lastSavedSecond = 0
    let savedPosition = subtitleRestart?.position ?? (fromBeginning ? 0 : (resumeStore.record(for: item.id, source: item.source)?.resumablePosition ?? 0))
    playbackSourceID = item.source
    elapsed = 0
    duration = 0
    paused = false
    playerButton = 1
    playerControlsVisible = true
    let engine = VLCPlaybackEngine(startPosition: savedPosition, containerPlan: containerPlan, subtitle: subtitleRestart?.subtitle,
      audioAccess: localSubtitleContext?.access, rate: playbackRate, automaticSubtitles: subtitleRestart?.userSubtitleChoice != true)
    hasUserSubtitleChoice = subtitleRestart?.userSubtitleChoice == true
    engine.initialVolume = effectivePlaybackVolume
    let initialSelectionReason = playbackSelectionReason
    engine.onAudioStrategy = { [weak self, weak engine] summary in
      guard let self, let engine, self.vlcEngine === engine, !summary.isEmpty else { return }
      self.playbackSelectionReason = initialSelectionReason.replacingOccurrences(of: containerPlan.reason, with: summary)
    }
    protectsUnverifiedResume = savedPosition > 0
    playbackRetryItem = item
    playbackRetryFromBeginning = fromBeginning
    beginHistoryForPlayback(item)
    var ready = false
    var pauseAfterRestart = subtitleRestart?.paused == true
    engine.onUpdate = { [weak self, weak engine] value in
      guard let self, let engine, self.vlcEngine === engine else { return }
      self.elapsed = value.elapsed
      if value.duration > 0 { self.duration = value.duration }
      if value.state == 7 {
        self.presentPlaybackInterruption("此片源暂时无法播放。可以重新播放，或返回选择其他内容。", failure: true)
        self.paused = true
        self.showPlayerControls()
      }
      if value.state == 3 && !ready {
        ready = true
        self.prepareAutomaticLocalSubtitle()
        self.playbackState = "VLC 通用播放 · HDR / 杜比输出未验证"
        self.showPlayerControls()
      }
      if self.protectsUnverifiedResume, self.playbackInterruption == nil, value.duration > 0 {
        if subtitleRestart == nil && (value.duration <= 30 || savedPosition >= value.duration - 15) {
          engine.pause(true)
          self.presentPlaybackInterruption("片源长度已变化，无法恢复上次位置。请返回后选择从头播放。", failure: true)
        } else if value.state == 3, value.elapsed > 0, value.displayedPictures > 0 {
          if abs(value.elapsed - savedPosition) > 2 {
            engine.pause(true)
            self.presentPlaybackInterruption("播放器未能准确恢复上次位置，已暂停并保留原进度。请返回后选择从头播放，或手动选择其他播放引擎。", failure: true)
          } else { self.protectsUnverifiedResume = false }
        }
      }
      if value.state == 3 && self.playbackInterruption == nil { self.paused = false }
      if value.state == 4 || value.state == 6 { self.paused = true }
      if value.state == 6 { self.markPlaybackCompleted() }
      if pauseAfterRestart, value.state == 3, value.displayedPictures > 0, !self.protectsUnverifiedResume {
        pauseAfterRestart = false; engine.pause(true); self.paused = true
      }
      if Int(value.elapsed) / 10 != self.lastSavedSecond / 10 {
        self.saveProgress()
        self.lastSavedSecond = Int(value.elapsed)
      }
    }
    engine.onError = { [weak self, weak engine] message in
      guard let self, let engine, self.vlcEngine === engine else { return }
      self.presentPlaybackInterruption("播放已中断：\(message)", failure: true)
      self.paused = true
      self.showPlayerControls()
    }
    vlcEngine = engine
    engine.start(url: url)
  }
}

