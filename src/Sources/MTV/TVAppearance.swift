import MTVCore
import AppKit
import SwiftUI

enum TVAppearance: String, CaseIterable {
  case system, dark, light
  var title: String { switch self { case .system: return "跟随系统"; case .dark: return "深色"; case .light: return "浅色" } }
  var scheme: ColorScheme? { switch self { case .system: return nil; case .dark: return .dark; case .light: return .light } }
  var nsAppearance: NSAppearance? {
    switch self {
    case .system: return nil
    case .dark: return NSAppearance(named: .darkAqua)
    case .light: return NSAppearance(named: .aqua)
    }
  }
}

enum TVPalette {
  static let background = Color(nsColor: NSColor(name: nil) { appearance in
    appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
      ? NSColor(white: 0.025, alpha: 1) : NSColor(white: 0.95, alpha: 1)
  })
  static let surface = Color(nsColor: .controlBackgroundColor)
}

private struct TVGlassStyle: ViewModifier {
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(\.tvGlassEnabled) private var enabled
  let radius: CGFloat
  @ViewBuilder func body(content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
    if !enabled || reduceTransparency {
      content.background(TVPalette.surface, in: shape)
    } else if #available(macOS 26, *) {
      content.glassEffect(.regular, in: shape)
    } else {
      content.background(.regularMaterial, in: shape)
    }
  }
}
private struct TVGlassKey: EnvironmentKey { static let defaultValue = true }
extension EnvironmentValues {
  var tvGlassEnabled: Bool { get { self[TVGlassKey.self] } set { self[TVGlassKey.self] = newValue } }
}
extension View { func tvGlass(radius: CGFloat = 28) -> some View { modifier(TVGlassStyle(radius: radius)) } }

struct TVPopupBackdrop: View {
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  var body: some View {
    Color.black.opacity(reduceTransparency ? 0.78 : 0.64).ignoresSafeArea()
  }
}

private struct TVPopupSurface: ViewModifier {
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(\.tvGlassEnabled) private var glassEnabled
  let radius: CGFloat
  @ViewBuilder func body(content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
    let fill = colorScheme == .dark ? Color(white: 0.11).opacity(0.94) : Color(white: 0.96).opacity(0.95)
    let border = colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.10)
    if !glassEnabled || reduceTransparency {
      content
        .foregroundStyle(colorScheme == .dark ? Color.white : Color.black)
        .background(fill, in: shape)
        .overlay(shape.strokeBorder(border, lineWidth: 1))
        .shadow(color: .black.opacity(0.42), radius: 28, y: 14)
    } else {
      content
        .foregroundStyle(colorScheme == .dark ? Color.white : Color.black)
        .background {
          shape.fill(fill)
            .background(.ultraThinMaterial, in: shape)
        }
        .overlay(shape.strokeBorder(border, lineWidth: 1))
        .shadow(color: .black.opacity(0.45), radius: 32, y: 14)
    }
  }
}

extension View {
  func tvPopupSurface(radius: CGFloat = 28) -> some View { modifier(TVPopupSurface(radius: radius)) }
}

extension AppModel {
  func applySystemAppearance() {
    let target = appearance.nsAppearance
    NSApp.appearance = target
    for window in NSApp.windows where window.identifier?.rawValue == "MTVMainWindow" {
      window.appearance = target
    }
  }
  func setAppearance(_ value: TVAppearance) {
    appearance = value
    applySystemAppearance()
    if !CommandLine.arguments.contains("--ui-smoke") { UserDefaults.standard.set(value.rawValue, forKey: "mtv.appearance") }
  }
  func setGlass(_ enabled: Bool) {
    glassEnabled = enabled
    if !CommandLine.arguments.contains("--ui-smoke") { UserDefaults.standard.set(enabled, forKey: "mtv.glass") }
  }
  func handleAppearance(_ action: InputAction) {
    switch action {
    case .up, .left: appearanceSelection = max(0, appearanceSelection - 1)
    case .down, .right: appearanceSelection = min(4, appearanceSelection + 1)
    case .select:
      if appearanceSelection < 3 { setAppearance(TVAppearance.allCases[appearanceSelection]) }
      else { setGlass(appearanceSelection == 3) }
    default: break
    }
  }
}

struct TVAppearancePanel: View {
  @ObservedObject var model: AppModel
  var body: some View {
    ZStack {
      TVPopupBackdrop()
      VStack(alignment: .leading, spacing: 20) {
        HStack {
          Text(L("外观")).font(.system(size: 30, weight: .bold))
          Spacer()
        }
        VStack(alignment: .leading, spacing: 10) {
          Text(L("主题")).font(.system(size: 16, weight: .semibold)).foregroundStyle(.secondary)
          HStack(spacing: 12) {
            ForEach(0..<3, id: \.self) { index in
              let item = TVAppearance.allCases[index]
              let active = item == model.appearance
              TVButton(selected: model.appearanceSelection == index,
                action: { model.appearanceSelection = index; model.handleAppearance(.select) },
                hover: { model.appearanceSelection = index }) {
                HStack(spacing: 8) {
                  Text(item.title)
                  if active { Image(systemName: "checkmark").font(.system(size: 14, weight: .bold)) }
                }.font(.system(size: 19, weight: active ? .semibold : .medium))
                  .frame(maxWidth: .infinity, minHeight: 54)
                  .background(.primary.opacity(active ? 0.12 : 0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
              }
            }
          }
        }
        VStack(alignment: .leading, spacing: 10) {
          Text(L("材质")).font(.system(size: 16, weight: .semibold)).foregroundStyle(.secondary)
          HStack(spacing: 12) {
            ForEach(3..<5, id: \.self) { index in
              let active = (index == 3 && model.glassEnabled) || (index == 4 && !model.glassEnabled)
              TVButton(selected: model.appearanceSelection == index,
                action: { model.appearanceSelection = index; model.handleAppearance(.select) },
                hover: { model.appearanceSelection = index }) {
                HStack(spacing: 8) {
                  Text(index == 3 ? L("玻璃") : L("简洁"))
                  if active { Image(systemName: "checkmark").font(.system(size: 14, weight: .bold)) }
                }.font(.system(size: 19, weight: active ? .semibold : .medium))
                  .frame(maxWidth: .infinity, minHeight: 54)
                  .background(.primary.opacity(active ? 0.12 : 0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
              }
            }
          }
        }
      }.padding(30).frame(width: 660).tvPopupSurface(radius: 28)
    }
  }
}
