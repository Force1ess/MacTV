import AppKit
import MTVCore
import SwiftUI

struct BilibiliFavoriteFolder: Identifiable, Hashable, Decodable {
  let id: String
  let title: String
  let count: Int
  var contains: Bool
}

struct ItemActionOption: Identifiable, Hashable {
  enum Kind: Hashable {
    case playOriginal
    case toggleWatchlist(inWatchlist: Bool)
    case removeContinueWatching(entryID: String)
    case clearResume
    case markWatched(continueWatchingID: String?)
    case matchMetadata
    case openCollection
    case bilibiliWatchLaterAdd
    case bilibiliWatchLaterRemove
    case bilibiliFavorites
    case quarkTogglePin
    case quarkDelete
    case localTrash
    case launchRetroArchGame
    case openRetroArchUI
    case launchInstalledApp(path: String, bundleID: String, name: String)
    case revealInFinder
  }

  let id: String
  let title: String
  let subtitle: String?
  let symbol: String
  let isDestructive: Bool
  let kind: Kind

  init(
    id: String, title: String, subtitle: String? = nil, symbol: String,
    isDestructive: Bool = false, kind: Kind
  ) {
    self.id = id
    self.title = title
    self.subtitle = subtitle
    self.symbol = symbol
    self.isDestructive = isDestructive
    self.kind = kind
  }
}

@MainActor final class ItemActionController: ObservableObject {
  enum Mode: Equatable {
    case actions([ItemActionOption])
    case confirm(title: String, detail: String, confirmTitle: String, option: ItemActionOption)
    case bilibiliFolders([BilibiliFavoriteFolder])
  }

  @Published private(set) var item: MediaItem?
  @Published private(set) var mode: Mode = .actions([])
  @Published var selection = 0
  @Published private(set) var busy = false
  @Published private(set) var errorMessage: String?

  private var rootOptions: [ItemActionOption] = []
  private var executor: ((MediaItem, ItemActionOption) -> Void)?
  private var favoriteToggler: ((MediaItem, BilibiliFavoriteFolder) -> Void)?

  var isPresented: Bool { item != nil }

  func present(
    item: MediaItem,
    options: [ItemActionOption],
    execute: @escaping (MediaItem, ItemActionOption) -> Void,
    toggleFavorite: @escaping (MediaItem, BilibiliFavoriteFolder) -> Void
  ) {
    guard !options.isEmpty else { return }
    self.item = item
    self.rootOptions = options
    self.mode = .actions(options)
    self.selection = 0
    self.busy = false
    self.errorMessage = nil
    self.executor = execute
    self.favoriteToggler = toggleFavorite
  }

  func close() {
    item = nil
    rootOptions = []
    mode = .actions([])
    selection = 0
    busy = false
    errorMessage = nil
    executor = nil
    favoriteToggler = nil
  }

  func setBusy(_ value: Bool, error: String? = nil) {
    busy = value
    if let error { errorMessage = error }
  }

  func showConfirm(title: String, detail: String, confirmTitle: String, option: ItemActionOption) {
    errorMessage = nil
    busy = false
    mode = .confirm(title: title, detail: detail, confirmTitle: confirmTitle, option: option)
    selection = 0 // Default to Cancel for safety
  }

  func showBilibiliFolders(_ folders: [BilibiliFavoriteFolder]) {
    errorMessage = nil
    busy = false
    mode = .bilibiliFolders(folders)
    selection = 0
  }

  func updateFavoriteState(folderID: String, contains: Bool) {
    guard case .bilibiliFolders(var folders) = mode,
      let index = folders.firstIndex(where: { $0.id == folderID })
    else { return }
    folders[index].contains = contains
    mode = .bilibiliFolders(folders)
    busy = false
    errorMessage = nil
  }

  func back() {
    guard !busy else { return }
    errorMessage = nil
    switch mode {
    case .actions:
      close()
    case .confirm, .bilibiliFolders:
      mode = .actions(rootOptions)
      selection = 0
    }
  }

  func handle(_ action: InputAction) {
    guard isPresented else { return }
    switch action {
    case .back, .home, .menu:
      if case .menu = action { close() } else { back() }
    case .up:
      guard !busy else { return }
      selection = max(0, selection - 1)
    case .down:
      guard !busy else { return }
      selection = min(maxSelectionIndex, selection + 1)
    case .left:
      guard !busy else { return }
      if case .confirm = mode { selection = 0 }
    case .right:
      guard !busy else { return }
      if case .confirm = mode { selection = 1 }
    case .select:
      guard !busy else { return }
      activate()
    default:
      break
    }
  }

  var maxSelectionIndex: Int {
    switch mode {
    case .actions(let options): return max(0, options.count - 1)
    case .confirm: return 1
    case .bilibiliFolders(let folders): return max(0, folders.count - 1)
    }
  }

  func activate() {
    guard !busy, let item else { return }
    switch mode {
    case .actions(let options):
      guard options.indices.contains(selection) else { return }
      let option = options[selection]
      switch option.kind {
      case .quarkDelete:
        showConfirm(
          title: L("移入夸克回收站？"),
          detail: L("「\(item.title)」将被移入夸克网盘回收站，可在夸克客户端回收站中恢复。"),
          confirmTitle: L("移入回收站"),
          option: option)
      case .localTrash:
        showConfirm(
          title: L("移至废纸篓？"),
          detail: L("「\(item.title)」对应的媒体文件将被移至系统废纸篓，并从当前影片库中移除。"),
          confirmTitle: L("移至废纸篓"),
          option: option)
      default:
        executor?(item, option)
      }
    case .confirm(_, _, _, let option):
      if selection == 0 {
        back()
      } else {
        executor?(item, option)
      }
    case .bilibiliFolders(let folders):
      guard folders.indices.contains(selection) else { return }
      favoriteToggler?(item, folders[selection])
    }
  }
}

struct ItemActionPanel: View {
  @ObservedObject var controller: ItemActionController

  var body: some View {
    ZStack {
      TVPopupBackdrop()
      VStack(alignment: .leading, spacing: 20) {
        header
        if let error = controller.errorMessage {
          Label(error, systemImage: "exclamationmark.circle")
            .font(.system(size: 16, weight: .medium))
            .foregroundStyle(.orange)
            .fixedSize(horizontal: false, vertical: true)
        }
        content
      }
      .padding(34)
      .frame(width: 620)
      .tvPopupSurface(radius: 28)
    }
  }

  private var header: some View {
    HStack(alignment: .top, spacing: 16) {
      VStack(alignment: .leading, spacing: 6) {
        Text(headerTitle)
          .font(.system(size: 24, weight: .bold))
          .lineLimit(2)
        if let subtitle = headerSubtitle, !subtitle.isEmpty {
          Text(subtitle)
            .font(.system(size: 15))
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
      }
      Spacer(minLength: 8)
      Button {
        controller.back()
      } label: {
        Image(systemName: isRootMode ? "xmark" : "chevron.left")
          .font(.system(size: 15, weight: .semibold))
          .foregroundStyle(.secondary)
          .frame(width: 38, height: 38)
          .background(.primary.opacity(0.08), in: Circle())
      }
      .buttonStyle(.plain)
      .focusable(false)
      .disabled(controller.busy)
    }
  }

  private var isRootMode: Bool {
    if case .actions = controller.mode { return true }
    return false
  }

  private var headerTitle: String {
    switch controller.mode {
    case .actions:
      return controller.item?.title ?? L("管理条目")
    case .confirm(let title, _, _, _):
      return title
    case .bilibiliFolders:
      return L("选择哔哩哔哩收藏夹")
    }
  }

  private var headerSubtitle: String? {
    switch controller.mode {
    case .actions:
      return controller.item?.subtitle
    case .confirm:
      return nil
    case .bilibiliFolders:
      return controller.item?.title
    }
  }

  @ViewBuilder private var content: some View {
    if controller.busy {
      HStack(spacing: 14) {
        ProgressView().controlSize(.regular)
        Text(L("正在处理…")).font(.system(size: 18)).foregroundStyle(.secondary)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.vertical, 20)
    } else {
      switch controller.mode {
      case .actions(let options):
        VStack(spacing: 10) {
          ForEach(Array(options.enumerated()), id: \.element.id) { index, option in
            TVButton(
              selected: controller.selection == index,
              action: {
                controller.selection = index
                controller.activate()
              },
              hover: { controller.selection = index }
            ) {
              HStack(spacing: 14) {
                Image(systemName: option.symbol)
                  .font(.system(size: 18, weight: .semibold))
                  .foregroundStyle(option.isDestructive ? Color.red : Color.primary)
                  .frame(width: 26)
                VStack(alignment: .leading, spacing: 2) {
                  Text(option.title)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(option.isDestructive ? Color.red : Color.primary)
                  if let sub = option.subtitle, !sub.isEmpty {
                    Text(sub)
                      .font(.system(size: 13))
                      .foregroundStyle(.secondary)
                  }
                }
                Spacer()
                if case .bilibiliFavorites = option.kind {
                  Image(systemName: "chevron.right")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.secondary)
                }
              }
              .padding(.horizontal, 18)
              .padding(.vertical, 14)
              .frame(maxWidth: .infinity, alignment: .leading)
            }
          }
        }
      case .confirm(_, let detail, let confirmTitle, _):
        VStack(alignment: .leading, spacing: 24) {
          Text(detail)
            .font(.system(size: 18))
            .foregroundStyle(.secondary)
            .lineSpacing(6)
            .fixedSize(horizontal: false, vertical: true)
          HStack(spacing: 16) {
            TVButton(
              selected: controller.selection == 0,
              action: { controller.selection = 0; controller.activate() },
              hover: { controller.selection = 0 }
            ) {
              Text(L("取消"))
                .font(.system(size: 18, weight: .semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
            }
            TVButton(
              selected: controller.selection == 1,
              action: { controller.selection = 1; controller.activate() },
              hover: { controller.selection = 1 }
            ) {
              Text(confirmTitle)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.red)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
            }
          }
        }
      case .bilibiliFolders(let folders):
        if folders.isEmpty {
          Text(L("未找到可用的收藏夹")).font(.system(size: 18)).foregroundStyle(.secondary).padding(.vertical, 14)
        } else {
          ScrollView {
            VStack(spacing: 10) {
              ForEach(Array(folders.enumerated()), id: \.element.id) { index, folder in
                TVButton(
                  selected: controller.selection == index,
                  action: {
                    controller.selection = index
                    controller.activate()
                  },
                  hover: { controller.selection = index }
                ) {
                  HStack(spacing: 14) {
                    Image(systemName: folder.contains ? "checkmark.circle.fill" : "circle")
                      .font(.system(size: 20, weight: .semibold))
                      .foregroundStyle(folder.contains ? Color.pink : Color.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                      Text(folder.title).font(.system(size: 18, weight: .semibold)).lineLimit(1)
                      Text(L("\(folder.count) 个视频")).font(.system(size: 13)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(folder.contains ? L("已收藏") : L("加入"))
                      .font(.system(size: 14, weight: .medium))
                      .foregroundStyle(folder.contains ? Color.pink : Color.secondary)
                  }
                  .padding(.horizontal, 18)
                  .padding(.vertical, 13)
                  .frame(maxWidth: .infinity, alignment: .leading)
                }
              }
            }
          }
          .frame(maxHeight: 380)
        }
      }
    }
  }
}
