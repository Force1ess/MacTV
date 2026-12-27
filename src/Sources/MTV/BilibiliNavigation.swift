import SwiftUI
import MTVCore

enum BilibiliChannel: String, CaseIterable {
  case popular, ranking, home, dynamic, favorites, watchLater, search
  var title: String {
    switch self {
    case .popular: "热门"
    case .ranking: "排行榜"
    case .home: "推荐"
    case .dynamic: "动态"
    case .favorites: "收藏夹"
    case .watchLater: "稍后再看"
    case .search: "搜索"
    }
  }
}

struct BilibiliNavigation: View {
  @ObservedObject var model: AppModel
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  var body: some View {
    HStack(spacing: 10) {
      ForEach(Array(BilibiliChannel.allCases.enumerated()), id: \.offset) { index, channel in
        let focused = model.focus.row == model.bilibiliChannelRow && model.focus.column == index
        let active = model.bilibiliChannel == channel
        Button {
          if channel == .search && active {
            model.showKeyboard()
          } else {
            model.selectBilibiliChannel(at: index, openSearchIfEmpty: channel == .search)
          }
        } label: {
          HStack(spacing: 6) {
            if channel == .search {
              Image(systemName: "magnifyingglass").font(.system(size: 15, weight: .semibold))
            }
            Text(channel == .search && !model.search.isEmpty ? model.search : LT(channel.title))
              .font(.system(size: 18, weight: .semibold))
              .lineLimit(1)
              .frame(maxWidth: channel == .search ? 160 : nil)
          }
            .foregroundStyle(focused ? Color(nsColor: .textBackgroundColor) : Color.primary.opacity(active ? 1 : 0.62))
            .padding(.horizontal, 22).frame(height: 44)
            .background(focused ? Color.primary : Color.primary.opacity(active ? 0.14 : 0.05), in: Capsule())
            .animation(reduceMotion ? nil : .timingCurve(0.22, 0.8, 0.25, 1, duration: 0.18), value: focused)
        }.buttonStyle(.plain).tvPointerFocus {
          model.focus.select(row: model.bilibiliChannelRow, column: index)
        }
      }
      Spacer(minLength: 0)
    }.id("row-\(model.bilibiliChannelRow)")
  }
}
