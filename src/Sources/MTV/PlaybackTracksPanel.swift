import SwiftUI
import MTVCore

struct PlaybackTracksPanel: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @ObservedObject var controller: PlaybackTracksController
  var body: some View {
    ZStack {
      TVPopupBackdrop()
      VStack(alignment: .leading, spacing: 18) {
        HStack {
          Text(controller.kind.title).font(.system(size: 30, weight: .bold))
          Spacer()
          Button { controller.close() } label: {
            Image(systemName: "xmark")
              .font(.system(size: 15, weight: .semibold)).foregroundStyle(.secondary)
              .frame(width: 36, height: 36).background(.primary.opacity(0.08), in: Circle())
          }.buttonStyle(.plain).focusable(false).accessibilityLabel(L("关闭"))
        }
        if controller.loading { ProgressView(L("读取中…")) }
        if controller.busy { ProgressView(L("应用中…")) }
        if !controller.message.isEmpty { Text(controller.message).font(.system(size: 16)).foregroundStyle(.orange) }
        ScrollViewReader { scroll in
          ScrollView {
            VStack(spacing: 10) {
              ForEach(Array(controller.options.enumerated()), id: \.element.id) { index, option in
                let active = controller.isSelected(option)
                TVButton(selected: !controller.loading && controller.selection == index,
                  action: { controller.selection = index; controller.activate() },
                  hover: { if !controller.busy { controller.selection = index } }) {
                  HStack(spacing: 16) {
                    Image(systemName: controller.kind == .audio ? "waveform" : "captions.bubble")
                    VStack(alignment: .leading, spacing: 4) {
                      Text(option.title).font(.system(size: 20, weight: active ? .semibold : .medium)).lineLimit(2)
                      if !option.detail.isEmpty { Text(option.detail).font(.system(size: 14)).foregroundStyle(.secondary).lineLimit(1) }
                    }
                    Spacer()
                    if active { Image(systemName: "checkmark").fontWeight(.bold) }
                  }.padding(.horizontal, 20).padding(.vertical, 16).frame(maxWidth: .infinity, alignment: .leading)
                    .background(.primary.opacity(active ? 0.12 : 0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }.id(index).disabled(controller.busy)
              }
            }.padding(6)
          }.scrollIndicators(.hidden)
            .onChange(of: controller.selection) { _, index in
              withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { scroll.scrollTo(index, anchor: .center) }
            }
            .onChange(of: controller.loading) { _, value in if !value { scroll.scrollTo(controller.selection, anchor: .center) } }
        }
      }.padding(30).frame(width: 700, height: 560)
        .tvPopupSurface(radius: 28)
        .overlay(RoundedRectangle(cornerRadius: 28).stroke(.white.opacity(0.08), lineWidth: 1))
    }
  }
}
