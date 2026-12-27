import AppKit
import SwiftUI
import MTVCore

extension AppModel {
  var guideTitle: String { LT(["把影片带到大屏", "一次性完成系统权限引导", "连接喜欢的应用", "准备好遥控和声音"][setupGuideStep]) }
  var guideDescription: String { LT([
    "添加本地文件夹或 NAS，也可直接使用在线应用。",
    "在安装阶段一次性授予所需权限，之后日常浏览不再频繁弹窗打扰。",
    "扫码或从 Chrome 导入哔哩哔哩、夸克网盘登录。",
    "方向键选择，确定键播放，Esc / Backspace 返回。"
  ][setupGuideStep]) }
  var guideActions: [(String,String,String)] {
    switch setupGuideStep {
    case 0: return [("添加影片文件夹","这台 Mac 或外置硬盘中的影片","folder.badge.plus"),
      ("连接 NAS","家庭网络里的共享文件夹","externaldrive.connected.to.line.below"),
      ("管理影片来源","查看、切换或移除已添加的目录","rectangle.stack")]
    case 1:
      let photosState = SystemPermissions.photosStatus().label
      let musicState = SystemPermissions.appleMusicStatus().label
      let axState = SystemPermissions.accessibilityStatus().label
      return [
        ("一键请求常用权限（照片与音乐）", "统一触发 Apple 照片图库与 Apple Music 授权，后续不再弹窗", "checkmark.shield"),
        ("照片图库 · \(photosState)", "浏览 Apple 照片、实况照片、视频、个人相簿与共享相簿", "photo.on.rectangle.angled"),
        ("Apple Music 控制 · \(musicState)", "读取 Apple Music 歌单并在后台无打扰播放", "music.note"),
        ("辅助功能 · \(axState)", "Steam 等外置应用关闭后自动返回 MacTV", "accessibility"),
        ("文件与完全磁盘访问", "外置硬盘、NAS 或从 Chrome 导入登录时需要", "externaldrive.badge.checkmark")
      ]
    case 2: return [("登录哔哩哔哩","扫码或在登录页选择从 Chrome 导入","play.tv"),
      ("登录夸克网盘","扫码或在登录页选择从 Chrome 导入","qrcode")]
    default: return [("选择声音输出","跟随系统，或单独选择电视与扬声器","speaker.wave.2")]
    }
  }
  func presentSetupGuide() {
    setupGuideStep = 0; setupGuideSelection = 0; setupGuideVisible = true
    if !CommandLine.arguments.contains("--ui-smoke") { UserDefaults.standard.set(true,forKey:"mtv.setup.seen") }
  }
  func finishSetupGuide(completed: Bool) {
    setupGuideVisible = false
    if !CommandLine.arguments.contains("--ui-smoke") {
      UserDefaults.standard.set(true,forKey:"mtv.setup.seen")
      if completed { UserDefaults.standard.set(true,forKey:"mtv.setup.completed") }
    }
  }
  func activateSetupGuide() {
    let count = guideActions.count, selected = setupGuideSelection
    if selected == count {
      if setupGuideStep > 0 { setupGuideStep -= 1; setupGuideSelection = 0 }
      return
    }
    if selected == count + 1 {
      if setupGuideStep == 3 { finishSetupGuide(completed:true) }
      else { setupGuideStep += 1; setupGuideSelection = 0 }
      return
    }
    if selected == count + 2 { finishSetupGuide(completed:false); return }
    guard guideActions.indices.contains(selected) else { return }
    switch (setupGuideStep,selected) {
    case (0,0): chooseRoot()
    case (0,1): smb.present()
    case (0,2): presentSavedSources()
    case (1,0):
      Task { @MainActor in
        await SystemPermissions.requestAllBundledPermissionsForSetup()
        self.objectWillChange.send()
      }
    case (1,1):
      Task { @MainActor in
        _ = await SystemPermissions.requestPhotosForSetup()
        self.objectWillChange.send()
      }
    case (1,2):
      Task { @MainActor in
        _ = await SystemPermissions.requestAppleMusicForSetup()
        self.objectWillChange.send()
      }
    case (1,3):
      SystemPermissions.requestAccessibilityForSetup()
    case (1,4):
      SystemPermissions.openPrivacyPane("Privacy_AllFiles")
    case (2,0): if let plugin = plugins.first(where:{$0.id == "mtv.bilibili"}) { showLogin(plugin) }
    case (2,1): if let plugin = plugins.first(where:{$0.id == "mtv.quark"}) { showLogin(plugin) }
    case (3,0): presentAudioOutputs()
    default: break
    }
  }
}

struct SetupGuide: View {
  @ObservedObject var model: AppModel
  var body: some View {
    ZStack {
      Color(white:0.025).ignoresSafeArea()
      VStack(alignment:.leading,spacing:20) {
        HStack(spacing:12) {
          ForEach(0..<4) { index in
            Capsule().fill(index <= model.setupGuideStep ? .white:.white.opacity(0.12)).frame(width:64,height:5)
          }
          Spacer()
          Text(LT("MacTV · 开始使用")).font(.system(size:16,weight:.medium)).foregroundStyle(.secondary)
        }
        Text(model.guideTitle).font(.system(size:42,weight:.bold)).tracking(-1)
        Text(model.guideDescription)
          .font(.system(size: 16)).foregroundStyle(.secondary)
        if model.setupGuideStep == 3 {
          VStack(alignment: .leading, spacing: 12) {
            Label(model.guideInputDevices?.summary ?? LT("正在检查已连接的遥控器与触控板…"), systemImage: "dpad")
              .font(.system(size: 16, weight: .medium)).lineLimit(2)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 12) {
              ForEach(TVKeyBindings.guide, id: \.action) { binding in
                HStack {
                  Text(LT(binding.action)).foregroundStyle(.secondary)
                  Spacer()
                  Text(LT(binding.keys)).fontWeight(.medium)
                }.font(.system(size: 16)).padding(14)
                  .background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 12))
              }
            }
          }.task {
            while !Task.isCancelled {
              model.guideInputDevices = await Task.detached(priority: .utility) { InputDeviceInventory.scan() }.value
              do { try await Task.sleep(for: .seconds(5)) } catch { return }
            }
          }
        }
        VStack(spacing:10) {
          ForEach(model.guideActions.indices,id:\.self) { index in
            let action = model.guideActions[index]
            TVButton(selected:model.setupGuideSelection == index,
              action:{ model.setupGuideSelection = index; model.activateSetupGuide() },hover:{ model.setupGuideSelection = index }) {
              HStack(spacing:20) {
                Image(systemName:action.2).font(.system(size:25)).frame(width:36)
                VStack(alignment:.leading,spacing:4) {
                  Text(LT(action.0)).font(.system(size:21,weight:.semibold))
                  if !action.1.isEmpty {
                    Text(LT(action.1)).font(.system(size:14)).foregroundStyle(.secondary).lineLimit(1)
                  }
                }
                Spacer(); Image(systemName:"chevron.right").foregroundStyle(.secondary)
              }.padding(.horizontal, 22).padding(.vertical, 16).frame(maxWidth:.infinity,alignment:.leading)
            }
          }
        }
        HStack(spacing:18) {
          footer(model.guideActions.count,"上一步").disabled(model.setupGuideStep == 0)
          Spacer()
          footer(model.guideActions.count + 2,"稍后设置")
          footer(model.guideActions.count + 1,model.setupGuideStep == 3 ? "开始使用":"下一步")
        }
      }.padding(38).frame(width:1060)
    }
  }
  private func footer(_ index: Int,_ title: String) -> some View {
    TVButton(selected:model.setupGuideSelection == index,
      action:{ model.setupGuideSelection = index; model.activateSetupGuide() },hover:{ model.setupGuideSelection = index }) {
      Text(LT(title)).font(.system(size:20,weight:.semibold)).padding(.horizontal,26).padding(.vertical,18)
    }
  }
}
