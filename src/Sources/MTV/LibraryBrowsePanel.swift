import SwiftUI
import MTVCore

struct LibraryBrowsePanel: View {
  @ObservedObject var controller: LibraryBrowseController
  var body: some View {
    ZStack {
      TVPopupBackdrop()
      VStack(alignment: .leading, spacing: 20) {
        HStack(alignment: .firstTextBaseline) {
          Text(L("筛选与排序")).font(.system(size: 32, weight: .bold))
          Spacer()
          Button { controller.close() } label: {
            Image(systemName: "xmark")
              .font(.system(size: 15, weight: .semibold))
              .foregroundStyle(.secondary)
              .frame(width: 36, height: 36)
              .background(.primary.opacity(0.08), in: Circle())
          }.buttonStyle(.plain).focusable(false).accessibilityLabel(L("关闭"))
        }
        VStack(alignment: .leading, spacing: 10) {
          Text(L("分类")).font(.system(size: 16, weight: .semibold)).foregroundStyle(.secondary)
          HStack(spacing: 12) {
            ForEach(Array(LibraryBrowseKind.allCases.enumerated()), id: \.element) { column, kind in
              let active = controller.draft.kind == kind
              TVButton(selected: controller.row == 0 && controller.column == column,
                action: { controller.row = 0; controller.column = column; controller.activate() },
                hover: { controller.row = 0; controller.column = column }) {
                HStack(spacing: 10) {
                  Text(kind.title)
                  if active { Image(systemName: "checkmark").font(.system(size: 15, weight: .bold)) }
                }
                .font(.system(size: 19, weight: active ? .semibold : .medium))
                .frame(maxWidth: .infinity, minHeight: 54)
                .background(.primary.opacity(active ? 0.12 : 0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
              }
            }
          }
        }
        VStack(alignment: .leading, spacing: 10) {
          Text(L("排序")).font(.system(size: 16, weight: .semibold)).foregroundStyle(.secondary)
          HStack(spacing: 10) {
            ForEach(Array(LibraryBrowseOrder.allCases.enumerated()), id: \.element) { column, order in
              let active = controller.draft.order == order
              TVButton(selected: controller.row == 1 && controller.column == column,
                action: { controller.row = 1; controller.column = column; controller.activate() },
                hover: { controller.row = 1; controller.column = column }) {
                HStack(spacing: 8) {
                  Text(order.title).lineLimit(1).minimumScaleFactor(0.85)
                  if active { Image(systemName: "checkmark").font(.system(size: 14, weight: .bold)) }
                }
                .font(.system(size: 18, weight: active ? .semibold : .medium))
                .frame(maxWidth: .infinity, minHeight: 54)
                .background(.primary.opacity(active ? 0.12 : 0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
              }
            }
            Rectangle().fill(.primary.opacity(0.14)).frame(width: 1, height: 34).padding(.horizontal, 4)
            let reverseColumn = LibraryBrowseController.reversedColumn
            let isReversed = controller.draft.reversed
            TVButton(selected: controller.row == 1 && controller.column == reverseColumn,
              action: { controller.row = 1; controller.column = reverseColumn; controller.activate() },
              hover: { controller.row = 1; controller.column = reverseColumn }) {
              HStack(spacing: 7) {
                Image(systemName: "arrow.up.arrow.down").font(.system(size: 15, weight: .semibold))
                Text(L("逆序")).lineLimit(1)
              }
              .font(.system(size: 18, weight: isReversed ? .semibold : .medium))
              .foregroundStyle(isReversed ? Color(nsColor: .textBackgroundColor) : .primary)
              .padding(.horizontal, 18)
              .frame(minWidth: 112, minHeight: 54)
              .background(
                isReversed ? Color.primary : Color.primary.opacity(0.05),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
              )
            }
          }
        }
      }
      .padding(30)
      .frame(width: 960)
      .tvPopupSurface(radius: 28)
    }
  }
}
