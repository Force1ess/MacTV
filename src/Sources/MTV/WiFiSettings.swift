import AppKit
@preconcurrency import CoreWLAN
import Darwin
import Foundation
import MTVCore
import SwiftUI

struct WiFiNetworkItem: Identifiable, Equatable {
  let ssid: String
  let rssi: Int
  let isSecured: Bool
  let isCurrent: Bool
  let isSaved: Bool
  let bandLabel: String

  var id: String { ssid }
  var signalSymbol: String {
    if rssi >= -58 { return "wifi" }
    if rssi >= -72 { return "wifi" }
    return "wifi"
  }
  var signalBars: Int {
    if rssi >= -55 { return 3 }
    if rssi >= -70 { return 2 }
    return 1
  }
}

@MainActor final class WiFiController: ObservableObject {
  @Published var isPresented = false
  @Published var selection = 0
  @Published private(set) var interfaceName = "en1"
  @Published private(set) var poweredOn = false
  @Published private(set) var currentSSID: String?
  @Published private(set) var currentIP: String?
  @Published private(set) var currentRSSI: Int?
  @Published private(set) var currentBand: String?
  @Published private(set) var networks: [WiFiNetworkItem] = []
  @Published private(set) var scanning = false
  @Published private(set) var busySSID: String?
  @Published var statusMessage: String?

  var onRequestPassword: ((String) -> Void)?

  private var scannedCWNetworks: [String: CWNetwork] = [:]
  private var savedSSIDs = Set<String>()
  private let ioQueue = DispatchQueue(label: "local.mtv.wifi", qos: .userInitiated)

  enum RowItem: Equatable {
    case powerToggle
    case rescan
    case disconnect
    case network(WiFiNetworkItem)
  }

  var isConnected: Bool {
    if currentSSID != nil { return true }
    if let ip = currentIP, !ip.isEmpty, poweredOn { return true }
    if let rssi = currentRSSI, rssi != 0, poweredOn { return true }
    return false
  }

  var rows: [RowItem] {
    var list: [RowItem] = [.powerToggle, .rescan]
    if isConnected { list.append(.disconnect) }
    list.append(contentsOf: networks.map(RowItem.network))
    return list
  }

  var summaryText: String {
    guard poweredOn else { return L("已关闭") }
    if let ssid = currentSSID, !ssid.isEmpty { return ssid }
    if let ip = currentIP, !ip.isEmpty { return L("已连接 · ") + ip }
    if isConnected { return L("已连接") }
    return L("未连接")
  }

  var headerStatusDetail: String {
    guard poweredOn else { return L("Wi-Fi 已关闭") }
    var parts: [String] = []
    if let ssid = currentSSID, !ssid.isEmpty { parts.append(ssid) }
    else if isConnected { parts.append(L("已连接")) }
    else { parts.append(L("未连接")) }
    if let band = currentBand, !band.isEmpty { parts.append(band) }
    if let ip = currentIP, !ip.isEmpty { parts.append(ip) }
    if let rssi = currentRSSI, rssi != 0 { parts.append("\(rssi) dBm") }
    return parts.joined(separator: " · ")
  }

  func refreshSummary() {
    guard let iface = CWWiFiClient.shared().interface() else {
      poweredOn = false
      currentSSID = nil
      currentIP = nil
      currentRSSI = nil
      currentBand = nil
      return
    }
    let name = iface.interfaceName ?? "en1"
    interfaceName = name
    poweredOn = iface.powerOn()
    currentSSID = iface.ssid()
    currentIP = Self.ipv4Address(for: name)
    let rssi = iface.rssiValue()
    currentRSSI = rssi != 0 ? rssi : nil
    if let ch = iface.wlanChannel() {
      switch ch.channelBand {
      case .band5GHz: currentBand = "5 GHz"
      case .band6GHz: currentBand = "6 GHz"
      case .band2GHz: currentBand = "2.4 GHz"
      default: currentBand = nil
      }
    } else {
      currentBand = nil
    }
  }

  func present() {
    statusMessage = nil
    refreshSummary()
    selection = 1
    isPresented = true
    scanNetworks()
  }

  func close() {
    isPresented = false
  }

  func move(_ delta: Int) {
    let count = rows.count
    guard count > 0 else { selection = 0; return }
    selection = max(0, min(count - 1, selection + delta))
  }

  private func clampSelection() {
    let count = rows.count
    if count == 0 { selection = 0 }
    else { selection = max(0, min(count - 1, selection)) }
  }

  func activate() {
    let all = rows
    guard all.indices.contains(selection) else { return }
    switch all[selection] {
    case .powerToggle:
      togglePower()
    case .rescan:
      scanNetworks()
    case .disconnect:
      disconnectCurrent()
    case .network(let net):
      connectOrPrompt(net)
    }
  }

  private func togglePower() {
    let target = !poweredOn
    statusMessage = target ? L("正在开启 Wi-Fi…") : L("正在关闭 Wi-Fi…")
    ioQueue.async { [weak self] in
      var errorMessage: String?
      if let iface = CWWiFiClient.shared().interface() {
        do { try iface.setPower(target) }
        catch { errorMessage = error.localizedDescription }
      } else {
        errorMessage = L("未检测到本机 Wi-Fi 网卡")
      }
      DispatchQueue.main.async {
        guard let self else { return }
        self.refreshSummary()
        if let errorMessage {
          self.statusMessage = L("切换 Wi-Fi 失败：") + errorMessage
        } else {
          self.statusMessage = target ? L("已开启 Wi-Fi") : L("已关闭 Wi-Fi")
          if target { self.scanNetworks() } else { self.networks = []; self.clampSelection() }
        }
      }
    }
  }

  private func disconnectCurrent() {
    statusMessage = L("正在断开当前 Wi-Fi…")
    ioQueue.async { [weak self] in
      CWWiFiClient.shared().interface()?.disassociate()
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
        guard let self else { return }
        self.refreshSummary()
        self.statusMessage = L("已断开 Wi-Fi")
        self.clampSelection()
      }
    }
  }

  func scanNetworks() {
    refreshSummary()
    guard poweredOn else {
      networks = []
      statusMessage = L("Wi-Fi 已关闭，请先开启 Wi-Fi")
      clampSelection()
      return
    }
    guard !scanning else { return }
    scanning = true
    statusMessage = L("正在扫描附近 Wi-Fi 网络…")
    let ifaceName = interfaceName
    ioQueue.async { [weak self] in
      let preferred = Self.loadPreferredSSIDs(interfaceName: ifaceName)
      guard let iface = CWWiFiClient.shared().interface() else {
        DispatchQueue.main.async {
          self?.scanning = false
          self?.statusMessage = L("未检测到本机 Wi-Fi 网卡")
        }
        return
      }
      do {
        let found = try iface.scanForNetworks(withName: nil)
        let activeSSID = iface.ssid()
        var bestBySSID: [String: CWNetwork] = [:]
        for net in found {
          guard let ssid = net.ssid, !ssid.isEmpty else { continue }
          if let existing = bestBySSID[ssid] {
            if net.rssiValue > existing.rssiValue { bestBySSID[ssid] = net }
          } else {
            bestBySSID[ssid] = net
          }
        }
        let items: [WiFiNetworkItem] = bestBySSID.values.compactMap { net in
          guard let ssid = net.ssid, !ssid.isEmpty else { return nil }
          let secured = !net.supportsSecurity(.none)
          let band: String
          switch net.wlanChannel?.channelBand {
          case .band5GHz: band = "5G"
          case .band6GHz: band = "6G"
          case .band2GHz: band = "2.4G"
          default: band = ""
          }
          return WiFiNetworkItem(
            ssid: ssid,
            rssi: net.rssiValue,
            isSecured: secured,
            isCurrent: activeSSID != nil && activeSSID == ssid,
            isSaved: preferred.contains(ssid),
            bandLabel: band
          )
        }.sorted { lhs, rhs in
          if lhs.isCurrent != rhs.isCurrent { return lhs.isCurrent }
          if lhs.isSaved != rhs.isSaved { return lhs.isSaved }
          return lhs.rssi > rhs.rssi
        }
        DispatchQueue.main.async {
          guard let self else { return }
          self.scanning = false
          self.savedSSIDs = preferred
          self.scannedCWNetworks = bestBySSID
          self.networks = items
          self.refreshSummary()
          self.statusMessage = items.isEmpty ? L("未发现附近 Wi-Fi 网络") : L("已发现 \(items.count) 个附近网络")
          self.clampSelection()
        }
      } catch {
        DispatchQueue.main.async {
          guard let self else { return }
          self.scanning = false
          self.statusMessage = L("扫描 Wi-Fi 失败：") + error.localizedDescription
        }
      }
    }
  }

  private func connectOrPrompt(_ item: WiFiNetworkItem) {
    guard busySSID == nil else { return }
    if !item.isSecured {
      connect(ssid: item.ssid, password: nil, promptOnFailure: false)
    } else if item.isSaved {
      connect(ssid: item.ssid, password: nil, promptOnFailure: true)
    } else {
      statusMessage = L("请输入「\(item.ssid)」的 Wi-Fi 密码")
      onRequestPassword?(item.ssid)
    }
  }

  func connect(ssid: String, password: String?, promptOnFailure: Bool = false) {
    guard busySSID == nil else { return }
    busySSID = ssid
    statusMessage = L("正在连接「\(ssid)」…")
    let cachedNetwork = scannedCWNetworks[ssid]
    let ifaceName = interfaceName
    ioQueue.async { [weak self] in
      var errorMessage: String?
      if let iface = CWWiFiClient.shared().interface() {
        do {
          let target: CWNetwork?
          if let cachedNetwork {
            target = cachedNetwork
          } else {
            target = try iface.scanForNetworks(withName: ssid).first
          }
          if let target {
            try iface.associate(to: target, password: password)
          } else if let password, !password.isEmpty {
            let status = Self.runNetworkSetup(args: ["-setairportnetwork", ifaceName, ssid, password])
            if status != 0 { errorMessage = L("未找到网络或密码不正确") }
          } else {
            errorMessage = L("未找到网络「\(ssid)」")
          }
        } catch {
          if let password, !password.isEmpty {
            let status = Self.runNetworkSetup(args: ["-setairportnetwork", ifaceName, ssid, password])
            if status != 0 { errorMessage = error.localizedDescription }
          } else {
            errorMessage = error.localizedDescription
          }
        }
      } else {
        errorMessage = L("未检测到本机 Wi-Fi 网卡")
      }
      DispatchQueue.main.async {
        guard let self else { return }
        self.busySSID = nil
        self.refreshSummary()
        if let errorMessage {
          if promptOnFailure {
            self.statusMessage = L("需要重新输入「\(ssid)」的密码")
            self.onRequestPassword?(ssid)
          } else {
            self.statusMessage = L("连接「\(ssid)」失败：") + errorMessage
          }
        } else {
          self.statusMessage = L("已连接到「\(ssid)」")
          self.scanNetworks()
        }
      }
    }
  }

  private nonisolated static func loadPreferredSSIDs(interfaceName: String) -> Set<String> {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/sbin/networksetup")
    process.arguments = ["-listpreferredwirelessnetworks", interfaceName]
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = Pipe()
    do {
      try process.run()
      process.waitUntilExit()
      let data = pipe.fileHandleForReading.readDataToEndOfFile()
      let text = String(decoding: data, as: UTF8.self)
      let lines = text.components(separatedBy: .newlines).dropFirst()
      return Set(lines.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
    } catch {
      return []
    }
  }

  private nonisolated static func runNetworkSetup(args: [String]) -> Int32 {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/sbin/networksetup")
    process.arguments = args
    process.standardOutput = Pipe()
    process.standardError = Pipe()
    do {
      try process.run()
      process.waitUntilExit()
      return process.terminationStatus
    } catch {
      return -1
    }
  }

  private static func ipv4Address(for interfaceName: String) -> String? {
    var addrList: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&addrList) == 0, let first = addrList else { return nil }
    defer { freeifaddrs(addrList) }
    var cursor: UnsafeMutablePointer<ifaddrs>? = first
    while let current = cursor {
      defer { cursor = current.pointee.ifa_next }
      guard let addr = current.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) else { continue }
      let name = String(cString: current.pointee.ifa_name)
      guard name == interfaceName else { continue }
      var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
      if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
        let ip = String(cString: host)
        if !ip.isEmpty { return ip }
      }
    }
    return nil
  }
}

struct WiFiPanel: View {
  @ObservedObject var controller: WiFiController

  private var networkStartIndex: Int { controller.isConnected ? 3 : 2 }

  var body: some View {
    ZStack {
      TVPopupBackdrop()
      VStack(alignment: .leading, spacing: 18) {
        HStack(alignment: .firstTextBaseline) {
          Label(L("Wi-Fi 网络"), systemImage: "wifi")
            .font(.system(size: 30, weight: .bold))
          Spacer()
          Text(controller.headerStatusDetail)
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(controller.isConnected ? Color.green : Color.secondary)
            .padding(.horizontal, 12).padding(.vertical, 5)
            .background(.primary.opacity(0.08), in: Capsule())
        }

        HStack(spacing: 12) {
          actionPill(
            index: 0,
            title: controller.poweredOn ? L("关闭 Wi-Fi") : L("开启 Wi-Fi"),
            symbol: controller.poweredOn ? "wifi.slash" : "wifi",
            busy: false
          )
          actionPill(
            index: 1,
            title: controller.scanning ? L("扫描中…") : L("重新扫描"),
            symbol: "arrow.clockwise",
            busy: controller.scanning
          )
          if controller.isConnected {
            actionPill(index: 2, title: L("断开当前网络"), symbol: "xmark.circle", busy: false)
          }
          Spacer(minLength: 0)
        }

        if let status = controller.statusMessage, !status.isEmpty {
          Text(status)
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(.secondary)
            .lineLimit(2)
        }

        ScrollViewReader { proxy in
          ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 8) {
              if controller.networks.isEmpty {
                HStack(spacing: 10) {
                  if controller.scanning { ProgressView().controlSize(.small) }
                  Text(controller.poweredOn
                    ? (controller.scanning ? L("正在搜索附近 Wi-Fi…") : L("暂无可用网络"))
                    : L("Wi-Fi 已关闭"))
                    .font(.system(size: 17))
                    .foregroundStyle(.secondary)
                }
                .padding(.vertical, 16)
              } else {
                ForEach(Array(controller.networks.enumerated()), id: \.element.id) { idx, net in
                  let rowIndex = networkStartIndex + idx
                  networkRow(net, rowIndex: rowIndex)
                    .id(rowIndex)
                }
              }
            }.padding(.vertical, 2)
          }
          .frame(maxHeight: 380)
          .onChange(of: controller.selection) { _, idx in
            withAnimation(.easeInOut(duration: 0.16)) { proxy.scrollTo(idx, anchor: .center) }
          }
        }

        Text(L("遥控 ↑↓ 选择网络，按确认连接（加密网络支持手机输入密码），按返回关闭"))
          .font(.system(size: 14))
          .foregroundStyle(.secondary)
      }
      .padding(32)
      .frame(width: 780)
      .tvPopupSurface(radius: 28)
    }
  }

  private func actionPill(index: Int, title: String, symbol: String, busy: Bool) -> some View {
    let selected = controller.selection == index
    return TVButton(
      selected: selected,
      action: { controller.selection = index; controller.activate() },
      hover: { controller.selection = index }
    ) {
      HStack(spacing: 8) {
        if busy { ProgressView().controlSize(.small) }
        else { Image(systemName: symbol) }
        Text(title)
      }
      .font(.system(size: 16, weight: .semibold))
      .padding(.horizontal, 18).frame(height: 44)
      .background(.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
  }

  private func networkRow(_ net: WiFiNetworkItem, rowIndex: Int) -> some View {
    let selected = controller.selection == rowIndex
    let busy = controller.busySSID == net.ssid
    return TVButton(
      selected: selected,
      action: { controller.selection = rowIndex; controller.activate() },
      hover: { controller.selection = rowIndex }
    ) {
      HStack(spacing: 14) {
        Image(systemName: "wifi")
          .font(.system(size: 19, weight: .medium))
          .opacity(net.signalBars == 3 ? 1 : (net.signalBars == 2 ? 0.72 : 0.45))
          .frame(width: 30)
        VStack(alignment: .leading, spacing: 3) {
          HStack(spacing: 8) {
            Text(net.ssid)
              .font(.system(size: 19, weight: .semibold))
              .lineLimit(1)
            if !net.bandLabel.isEmpty {
              Text(net.bandLabel)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 7).padding(.vertical, 2)
                .background(.primary.opacity(0.09), in: Capsule())
            }
          }
          Text("\(net.rssi) dBm" + (net.isSaved ? L(" · 已保存") : ""))
            .font(.system(size: 13))
            .foregroundStyle(.secondary)
        }
        Spacer()
        if busy {
          ProgressView().controlSize(.small)
        } else if net.isCurrent {
          Text(L("当前连接"))
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.green)
            .padding(.horizontal, 12).padding(.vertical, 5)
            .background(Color.green.opacity(0.16), in: Capsule())
        } else if net.isSecured {
          Image(systemName: "lock.fill")
            .font(.system(size: 14))
            .foregroundStyle(.secondary)
        }
      }
      .padding(.horizontal, 18).frame(height: 62)
      .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
    }
  }
}
