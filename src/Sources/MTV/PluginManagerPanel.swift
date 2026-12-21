import SwiftUI
import MTVCore

struct PluginManagerPanel: View {
  @ObservedObject var controller: PluginManagerController
  var body: some View {
    GeometryReader { geometry in
    ZStack {
      TVPopupBackdrop()
      VStack(alignment: .leading, spacing: 20) {
        Text(controller.title).font(.system(size: 38, weight: .bold))
        if !controller.summary.isEmpty {
          Text(controller.summary).font(.system(size: 18)).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
        }
        if !controller.message.isEmpty { Text(LT(controller.message)).foregroundStyle(.orange).lineLimit(3) }
        if controller.loading { ProgressView(L("正在处理…")) }
        ScrollViewReader { scroll in
          ScrollView {
            LazyVStack(spacing: 12) {
              ForEach(Array(controller.controls.enumerated()), id: \.offset) { index, control in
                TVButton(selected: controller.selection == index,
                  action: { controller.selection = index; controller.activate() },
                  hover: { controller.selection = index }) {
                  Text(label(control)).font(.system(size: 20, weight: .medium)).multilineTextAlignment(.leading)
                    .padding(20).frame(maxWidth: .infinity, alignment: .leading)
                }.id(index)
              }
            }.padding(10)
          }.onChange(of: controller.selection) { _, row in scroll.scrollTo(row, anchor: .center) }
        }
      }.padding(32).frame(width: min(1040, max(320, geometry.size.width - 64)),
        height: min(660, max(280, geometry.size.height - 64)))
        .tvPopupSurface(radius: 32)
    }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }
  private func label(_ control: PluginManagerController.Control) -> String {
    switch control {
    case .back: return L("返回")
    case .add: return L("从文件夹安装…")
    case .sources: return L("插件源")
    case .addSource: return L("添加 Git 仓库")
    case .openSource(let source): return LT(source.name) + " · " + (source.enabled ? L("已启用") : L("已停用"))
    case .toggleSource(let source): return source.enabled ? L("停用来源") : L("启用来源")
    case .removeSource: return L("移除来源（保留插件）")
    case .sourceReference: return L("切换分支或标签")
    case .refreshSource: return L("刷新目录")
    case .bundledCatalog: return L("内置插件目录")
    case .installEntry(let entry):
      let installed = controller.packages.first(where: { $0.id == entry.id })
      return entry.displayName + " · " + entry.version + (installed.map { " · " + L("已装 \($0.manifest.version)") } ?? "")
    case .open(let package): return "\(package.manifest.displayName) · \(package.manifest.version) · \(package.enabled ? L("已启用") : L("已停用"))"
    case .cancel: return L("取消")
    case .approve: return controller.review?.replacingVersion == nil ? L("允许并安装") : L("允许并更新")
    case .toggle(let package): return package.enabled ? L("停用") : L("启用")
    case .remove: return L("移除插件…")
    case .confirmRemove: return L("确认移除")
    case .info(let value): return value
    case .reload: return L("重新读取清单")
    case .reviewRecovery: return L("恢复安装清单…")
    case .confirmRecovery: return L("备份并重建清单")
    }
  }
}
