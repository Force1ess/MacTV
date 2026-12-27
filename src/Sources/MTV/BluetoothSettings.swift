import AppKit
import Foundation
@preconcurrency import IOBluetooth
import MTVCore
import SwiftUI

struct BluetoothDeviceItem: Identifiable, Equatable, Sendable {
  let address: String
  let name: String
  let isConnected: Bool
  let isPaired: Bool
  let symbol: String
  let rssi: Int?

  var id: String { address }

  static func symbolFor(major: BluetoothDeviceClassMajor, minor: BluetoothDeviceClassMinor) -> String {
    switch major {
    case BluetoothDeviceClassMajor(kBluetoothDeviceClassMajorAudio):
      switch minor {
      case BluetoothDeviceClassMinor(kBluetoothDeviceClassMinorAudioHeadphones),
           BluetoothDeviceClassMinor(kBluetoothDeviceClassMinorAudioHandsFree):
        return "headphones"
      default:
        return "hifispeaker.fill"
      }
    case BluetoothDeviceClassMajor(kBluetoothDeviceClassMajorPeripheral):
      let lowBits = minor & 0x3C
      if lowBits == BluetoothDeviceClassMinor(kBluetoothDeviceClassMinorPeripheral1Keyboard) {
        return "keyboard"
      }
      if lowBits == BluetoothDeviceClassMinor(kBluetoothDeviceClassMinorPeripheral1Pointing) {
        return "computermouse"
      }
      let sub = minor & 0x0F
      if sub == BluetoothDeviceClassMinor(kBluetoothDeviceClassMinorPeripheral2Gamepad)
        || sub == BluetoothDeviceClassMinor(kBluetoothDeviceClassMinorPeripheral2Joystick) {
        return "gamecontroller.fill"
      }
      if sub == BluetoothDeviceClassMinor(kBluetoothDeviceClassMinorPeripheral2RemoteControl) {
        return "appletvremote.gen4.fill"
      }
      return "dot.radiowaves.left.and.right"
    case BluetoothDeviceClassMajor(kBluetoothDeviceClassMajorPhone):
      return "iphone"
    case BluetoothDeviceClassMajor(kBluetoothDeviceClassMajorComputer):
      return "laptopcomputer"
    default:
      return "dot.radiowaves.left.and.right"
    }
  }

  static func symbolForMinorType(_ minorType: String?, name: String) -> String {
    let text = ((minorType ?? "") + " " + name).lowercased()
    if text.contains("headphone") || text.contains("airpods") || text.contains("earbud") || text.contains("耳机") {
      return "headphones"
    }
    if text.contains("speaker") || text.contains("音箱") || text.contains("homepod") {
      return "hifispeaker.fill"
    }
    if text.contains("keyboard") || text.contains("键盘") {
      return "keyboard"
    }
    if text.contains("trackpad") || text.contains("mouse") || text.contains("鼠标") {
      return "computermouse"
    }
    if text.contains("gamepad") || text.contains("controller") || text.contains("dualsense") || text.contains("xbox") || text.contains("手柄") {
      return "gamecontroller.fill"
    }
    if text.contains("remote") || text.contains("遥控") {
      return "appletvremote.gen4.fill"
    }
    return "dot.radiowaves.left.and.right"
  }
}

@MainActor final class BluetoothController: NSObject, ObservableObject, IOBluetoothDeviceInquiryDelegate, IOBluetoothDevicePairDelegate {
  @Published var isPresented = false
  @Published var selection = 0
  @Published private(set) var poweredOn = true
  @Published private(set) var pairedDevices: [BluetoothDeviceItem] = []
  @Published private(set) var discoveredDevices: [BluetoothDeviceItem] = []
  @Published private(set) var scanning = false
  @Published private(set) var refreshing = false
  @Published private(set) var busyAddress: String?
  @Published var statusMessage: String?

  private var inquiry: IOBluetoothDeviceInquiry?
  private var activePair: IOBluetoothDevicePair?
  private var deviceRefs: [String: IOBluetoothDevice] = [:]
  private let ioQueue = DispatchQueue(label: "local.mtv.bluetooth", qos: .userInitiated)
  private let profilerQueue = DispatchQueue(label: "local.mtv.bluetooth.profiler", qos: .userInitiated)

  enum RowItem: Equatable {
    case scanToggle
    case refresh
    case openSystemSettings
    case paired(BluetoothDeviceItem)
    case discovered(BluetoothDeviceItem)
  }

  var rows: [RowItem] {
    var list: [RowItem] = [.scanToggle, .refresh, .openSystemSettings]
    list.append(contentsOf: pairedDevices.map(RowItem.paired))
    list.append(contentsOf: discoveredDevices.map(RowItem.discovered))
    return list
  }

  var summaryText: String {
    guard poweredOn else { return L("已关闭") }
    let connected = pairedDevices.filter(\.isConnected).count
    return connected > 0 ? L("已连接 \(connected) 台") : L("已开启")
  }

  /// Safe, non-blocking refresh: reads paired Bluetooth devices off the main thread via system_profiler
  /// (never deadlocks main thread on IOBluetoothCoreBluetoothCoordinator TCC semaphore!).
  func refreshSummary(useIOBluetooth: Bool = false) {
    guard !refreshing else { return }
    refreshing = true
    profilerQueue.async { [weak self] in
      let snapshot = Self.readSystemProfilerSnapshot()
      DispatchQueue.main.async {
        guard let self else { return }
        if let snapshot {
          self.poweredOn = snapshot.poweredOn
          self.applyPairedDevices(snapshot.devices)
        }
        self.refreshing = false
      }
    }
    if useIOBluetooth {
      ioQueue.async { [weak self] in
        let state = IOBluetoothHostController.default()?.powerState
        let paired = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? []
        var items: [BluetoothDeviceItem] = []
        var refs: [String: IOBluetoothDevice] = [:]
        for device in paired {
          guard let addr = device.addressString, !addr.isEmpty else { continue }
          refs[addr.uppercased()] = device
          let rawName = (device.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
          let rawRSSI = Int(device.rawRSSI())
          items.append(BluetoothDeviceItem(
            address: addr.uppercased(),
            name: rawName.isEmpty ? addr : rawName,
            isConnected: device.isConnected(),
            isPaired: true,
            symbol: BluetoothDeviceItem.symbolFor(major: device.deviceClassMajor, minor: device.deviceClassMinor),
            rssi: rawRSSI != 127 && rawRSSI != 0 ? rawRSSI : nil
          ))
        }
        DispatchQueue.main.async {
          guard let self else { return }
          if let state { self.poweredOn = state == kBluetoothHCIPowerStateON }
          for (k, v) in refs { self.deviceRefs[k] = v }
          if !items.isEmpty { self.applyPairedDevices(items) }
        }
      }
    }
  }

  private func applyPairedDevices(_ incoming: [BluetoothDeviceItem]) {
    let sorted = incoming.sorted { lhs, rhs in
      if lhs.isConnected != rhs.isConnected { return lhs.isConnected }
      return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
    }
    pairedDevices = sorted
    let pairedAddrs = Set(sorted.map { $0.address.uppercased() })
    discoveredDevices.removeAll { pairedAddrs.contains($0.address.uppercased()) }
    clampSelection()
  }

  func present() {
    statusMessage = nil
    selection = pairedDevices.isEmpty ? 0 : 3
    clampSelection()
    isPresented = true
    refreshSummary(useIOBluetooth: true)
  }

  func close() {
    stopScan()
    activePair?.stop()
    activePair = nil
    busyAddress = nil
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
    case .scanToggle:
      if scanning { stopScan() } else { startScan() }
    case .refresh:
      statusMessage = L("正在刷新蓝牙设备列表…")
      refreshSummary(useIOBluetooth: true)
    case .openSystemSettings:
      if let url = URL(string: "x-apple.systempreferences:com.apple.BluetoothSettings") {
        NSWorkspace.shared.open(url)
      }
      statusMessage = L("已打开系统蓝牙设置（部分低功耗 BLE 设备需在系统设置中完成首次配对）")
    case .paired(let item):
      toggleConnection(item)
    case .discovered(let item):
      pairDevice(item)
    }
  }

  func startScan() {
    guard poweredOn else {
      statusMessage = L("本机蓝牙当前未开启，请先在系统设置中打开蓝牙")
      return
    }
    stopScan()
    discoveredDevices = []
    statusMessage = L("正在扫描附近蓝牙设备（约 10 秒）…")
    scanning = true
    ioQueue.async { [weak self] in
      guard let self else { return }
      let inq = IOBluetoothDeviceInquiry(delegate: self)
      inq?.inquiryLength = 10
      inq?.updateNewDeviceNames = true
      let result = inq?.start() ?? kIOReturnError
      DispatchQueue.main.async {
        if result == kIOReturnSuccess {
          self.inquiry = inq
        } else {
          self.scanning = false
          self.statusMessage = L("无法启动蓝牙扫描（错误码 \(result)），请检查系统蓝牙权限")
        }
      }
    }
  }

  func stopScan() {
    if let inquiry {
      inquiry.stop()
      inquiry.delegate = nil
      self.inquiry = nil
    }
    scanning = false
  }

  private func toggleConnection(_ item: BluetoothDeviceItem) {
    guard busyAddress == nil else { return }
    busyAddress = item.address
    let disconnect = item.isConnected
    statusMessage = disconnect ? L("正在断开 \(item.name)…") : L("正在连接 \(item.name)…")
    let existingRef = deviceRefs[item.address.uppercased()]
    ioQueue.async { [weak self] in
      let device = existingRef ?? IOBluetoothDevice(addressString: item.address)
      guard let device else {
        DispatchQueue.main.async {
          self?.busyAddress = nil
          self?.statusMessage = L("找不到该蓝牙设备")
        }
        return
      }
      let status: IOReturn = disconnect ? device.closeConnection() : device.openConnection()
      DispatchQueue.main.async {
        guard let self else { return }
        self.deviceRefs[item.address.uppercased()] = device
        self.busyAddress = nil
        self.refreshSummary(useIOBluetooth: true)
        if status == kIOReturnSuccess {
          self.statusMessage = disconnect ? L("已断开 \(item.name)") : L("已连接 \(item.name)")
        } else {
          self.statusMessage = disconnect
            ? L("断开 \(item.name) 失败（错误码 \(status)）")
            : L("连接 \(item.name) 失败，请确认设备已开机并在附近（错误码 \(status)）")
        }
      }
    }
  }

  private func pairDevice(_ item: BluetoothDeviceItem) {
    guard busyAddress == nil else { return }
    stopScan()
    busyAddress = item.address
    statusMessage = L("正在与 \(item.name) 配对…")
    let existingRef = deviceRefs[item.address.uppercased()]
    ioQueue.async { [weak self] in
      guard let self else { return }
      let device = existingRef ?? IOBluetoothDevice(addressString: item.address)
      guard let device else {
        DispatchQueue.main.async {
          self.busyAddress = nil
          self.statusMessage = L("找不到该蓝牙设备")
        }
        return
      }
      let pair = IOBluetoothDevicePair(device: device)
      pair?.delegate = self
      let status = pair?.start() ?? kIOReturnError
      DispatchQueue.main.async {
        self.deviceRefs[item.address.uppercased()] = device
        if status == kIOReturnSuccess {
          self.activePair = pair
        } else {
          self.busyAddress = nil
          self.statusMessage = L("发起配对失败（错误码 \(status)），可点击「系统蓝牙设置」完成配对")
        }
      }
    }
  }

  private nonisolated static func readSystemProfilerSnapshot() -> (poweredOn: Bool, devices: [BluetoothDeviceItem])? {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
    process.arguments = ["SPBluetoothDataType", "-json"]
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = Pipe()
    do {
      try process.run()
      process.waitUntilExit()
      let data = pipe.fileHandleForReading.readDataToEndOfFile()
      guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
        let entries = root["SPBluetoothDataType"] as? [[String: Any]],
        let first = entries.first else { return nil }
      let controller = first["controller_properties"] as? [String: Any]
      let stateRaw = (controller?["controller_state"] as? String ?? "").lowercased()
      let powered = stateRaw.isEmpty ? true : stateRaw.contains("on")
      var devices: [BluetoothDeviceItem] = []
      func parseList(_ raw: Any?, connected: Bool) {
        guard let list = raw as? [[String: [String: Any]]] else { return }
        for entry in list {
          for (name, info) in entry {
            let addr = ((info["device_address"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            guard !addr.isEmpty else { continue }
            let minor = info["device_minorType"] as? String
            let rssiVal = (info["device_rssi"] as? Int) ?? (info["device_rssi"] as? String).flatMap(Int.init)
            devices.append(BluetoothDeviceItem(
              address: addr,
              name: name,
              isConnected: connected,
              isPaired: true,
              symbol: BluetoothDeviceItem.symbolForMinorType(minor, name: name),
              rssi: rssiVal
            ))
          }
        }
      }
      parseList(first["device_connected"], connected: true)
      parseList(first["device_not_connected"], connected: false)
      return (powered, devices)
    } catch {
      return nil
    }
  }

  // MARK: - IOBluetoothDeviceInquiryDelegate

  nonisolated func deviceInquiryDeviceFound(_ sender: IOBluetoothDeviceInquiry!, device: IOBluetoothDevice!) {
    guard let device, let addr = device.addressString, !addr.isEmpty else { return }
    let upper = addr.uppercased()
    let rawName = (device.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let rawRSSI = Int(device.rawRSSI())
    let item = BluetoothDeviceItem(
      address: upper,
      name: rawName.isEmpty ? upper : rawName,
      isConnected: device.isConnected(),
      isPaired: device.isPaired(),
      symbol: BluetoothDeviceItem.symbolFor(major: device.deviceClassMajor, minor: device.deviceClassMinor),
      rssi: rawRSSI != 127 && rawRSSI != 0 ? rawRSSI : nil
    )
    Task { @MainActor [weak self] in
      guard let self else { return }
      self.deviceRefs[upper] = device
      if self.pairedDevices.contains(where: { $0.address.uppercased() == upper }) { return }
      if let idx = self.discoveredDevices.firstIndex(where: { $0.address.uppercased() == upper }) {
        self.discoveredDevices[idx] = item
      } else {
        self.discoveredDevices.append(item)
      }
    }
  }

  nonisolated func deviceInquiryDeviceNameUpdated(_ sender: IOBluetoothDeviceInquiry!, device: IOBluetoothDevice!, devicesRemaining: UInt32) {
    deviceInquiryDeviceFound(sender, device: device)
  }

  nonisolated func deviceInquiryComplete(_ sender: IOBluetoothDeviceInquiry!, error: IOReturn, aborted: Bool) {
    Task { @MainActor [weak self] in
      guard let self else { return }
      self.scanning = false
      self.inquiry = nil
      if !aborted {
        self.statusMessage = self.discoveredDevices.isEmpty
          ? L("扫描完成，未发现新的可配对设备（请确认设备处于配对模式）")
          : L("扫描完成，发现 \(self.discoveredDevices.count) 台附近设备")
      }
    }
  }

  // MARK: - IOBluetoothDevicePairDelegate

  nonisolated func devicePairingUserConfirmationRequest(_ sender: Any!, numericValue: BluetoothNumericValue) {
    (sender as? IOBluetoothDevicePair)?.replyUserConfirmation(true)
  }

  nonisolated func devicePairingPINCodeRequest(_ sender: Any!) {
    Task { @MainActor [weak self] in
      self?.statusMessage = L("该设备需要 PIN 码配对，请在「系统蓝牙设置」中完成配对")
    }
  }

  nonisolated func devicePairingFinished(_ sender: Any!, error: IOReturn) {
    let device = (sender as? IOBluetoothDevicePair)?.device()
    let name = device?.name ?? device?.addressString ?? L("设备")
    Task { @MainActor [weak self] in
      guard let self else { return }
      self.activePair = nil
      self.busyAddress = nil
      self.refreshSummary(useIOBluetooth: true)
      if error == kIOReturnSuccess {
        self.statusMessage = L("已配对 \(name)，正在连接…")
        if let device, !device.isConnected() {
          self.ioQueue.async {
            _ = device.openConnection()
            DispatchQueue.main.async {
              self.refreshSummary(useIOBluetooth: true)
              self.statusMessage = L("已配对并连接 \(name)")
            }
          }
        }
      } else {
        self.statusMessage = L("与 \(name) 配对未完成（错误码 \(error)），可尝试「系统蓝牙设置」")
      }
    }
  }
}

struct BluetoothPanel: View {
  @ObservedObject var controller: BluetoothController

  var body: some View {
    ZStack {
      TVPopupBackdrop()
      VStack(alignment: .leading, spacing: 18) {
        HStack(alignment: .firstTextBaseline) {
          Label(L("蓝牙设备"), systemImage: "dot.radiowaves.left.and.right")
            .font(.system(size: 30, weight: .bold))
          Spacer()
          Text(controller.summaryText)
            .font(.system(size: 16, weight: .medium))
            .foregroundStyle(controller.poweredOn ? Color.green : Color.secondary)
            .padding(.horizontal, 12).padding(.vertical, 5)
            .background(.primary.opacity(0.08), in: Capsule())
        }

        HStack(spacing: 12) {
          actionPill(
            index: 0,
            title: controller.scanning ? L("停止扫描") : L("扫描附近设备"),
            symbol: controller.scanning ? "stop.circle" : "magnifyingglass",
            busy: controller.scanning
          )
          actionPill(index: 1, title: L("刷新"), symbol: "arrow.clockwise", busy: controller.refreshing)
          actionPill(index: 2, title: L("系统蓝牙设置"), symbol: "gearshape", busy: false)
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
            VStack(alignment: .leading, spacing: 14) {
              Text(L("已配对设备"))
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.secondary)
              if controller.pairedDevices.isEmpty {
                HStack(spacing: 10) {
                  if controller.refreshing { ProgressView().controlSize(.small) }
                  Text(controller.refreshing ? L("正在读取已配对设备…") : L("暂无已配对蓝牙设备"))
                    .font(.system(size: 16))
                    .foregroundStyle(.secondary)
                }.padding(.vertical, 10)
              } else {
                VStack(spacing: 8) {
                  ForEach(Array(controller.pairedDevices.enumerated()), id: \.element.id) { idx, device in
                    let rowIndex = 3 + idx
                    deviceRow(device, rowIndex: rowIndex, actionHint: device.isConnected ? L("按确认断开") : L("按确认连接"))
                      .id(rowIndex)
                  }
                }
              }

              if !controller.discoveredDevices.isEmpty || controller.scanning {
                Text(L("附近可添加设备"))
                  .font(.system(size: 16, weight: .semibold))
                  .foregroundStyle(.secondary)
                  .padding(.top, 6)
                if controller.discoveredDevices.isEmpty {
                  HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text(L("正在搜索处于配对模式的蓝牙设备…")).font(.system(size: 16)).foregroundStyle(.secondary)
                  }.padding(.vertical, 8)
                } else {
                  VStack(spacing: 8) {
                    ForEach(Array(controller.discoveredDevices.enumerated()), id: \.element.id) { idx, device in
                      let rowIndex = 3 + controller.pairedDevices.count + idx
                      deviceRow(device, rowIndex: rowIndex, actionHint: L("按确认配对"))
                        .id(rowIndex)
                    }
                  }
                }
              }
            }.padding(.vertical, 2)
          }
          .frame(maxHeight: 380)
          .onChange(of: controller.selection) { _, idx in
            withAnimation(.easeInOut(duration: 0.16)) { proxy.scrollTo(idx, anchor: .center) }
          }
        }

        Text(L("遥控 ↑↓ 选择设备，按确认连接/断开或配对，按返回关闭"))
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

  private func deviceRow(_ device: BluetoothDeviceItem, rowIndex: Int, actionHint: String) -> some View {
    let selected = controller.selection == rowIndex
    let busy = controller.busyAddress == device.address
    return TVButton(
      selected: selected,
      action: { controller.selection = rowIndex; controller.activate() },
      hover: { controller.selection = rowIndex }
    ) {
      HStack(spacing: 16) {
        Image(systemName: device.symbol)
          .font(.system(size: 20, weight: .medium))
          .frame(width: 34)
        VStack(alignment: .leading, spacing: 3) {
          Text(device.name)
            .font(.system(size: 19, weight: .semibold))
            .lineLimit(1)
          Text(selected ? actionHint : device.address)
            .font(.system(size: 13))
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        Spacer()
        if busy {
          ProgressView().controlSize(.small)
        } else if device.isConnected {
          Text(L("已连接"))
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.green)
            .padding(.horizontal, 12).padding(.vertical, 5)
            .background(Color.green.opacity(0.16), in: Capsule())
        } else if device.isPaired {
          Text(L("未连接"))
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(.secondary)
        } else {
          Text(L("可配对"))
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(.secondary)
        }
      }
      .padding(.horizontal, 18).frame(height: 64)
      .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
    }
  }
}
