import AppKit
import CoreImage.CIFilterBuiltins
import Darwin
import Foundation
import MTVCore
import Network
import SwiftUI

@MainActor final class PhoneCompanionService: ObservableObject {
  static let fixedPort: UInt16 = 18088

  @Published private(set) var running = false
  @Published private(set) var pin: String
  @Published private(set) var pairedCount: Int
  @Published private(set) var lastError: String?
  @Published var isPanelPresented = false
  @Published var panelSelection = 0

  private let authStore = PhoneCompanionAuthStore()
  private var listener: NWListener?
  private let queue = DispatchQueue(label: "mactv.phone.companion", qos: .userInitiated)
  private weak var model: AppModel?

  init() {
    pin = authStore.currentPin
    pairedCount = authStore.pairedCount
  }

  var localHostName: String {
    let raw = Host.current().localizedName?
      .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if !raw.isEmpty {
      let cleaned = raw
        .replacingOccurrences(of: " ", with: "-")
        .replacingOccurrences(of: ".local", with: "", options: [.anchored, .backwards, .caseInsensitive])
      if !cleaned.isEmpty { return cleaned + ".local" }
    }
    var buf = [CChar](repeating: 0, count: 256)
    if gethostname(&buf, buf.count) == 0 {
      let name = String(cString: buf)
      if !name.isEmpty {
        return name.hasSuffix(".local") ? name : name + ".local"
      }
    }
    return "Mac-mini.local"
  }

  var lanIPv4: String? {
    var ifaddr: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
    defer { freeifaddrs(ifaddr) }
    var fallback: String?
    var cursor: UnsafeMutablePointer<ifaddrs>? = first
    while let ptr = cursor {
      let flags = Int32(ptr.pointee.ifa_flags)
      let up = (flags & (IFF_UP | IFF_RUNNING)) == (IFF_UP | IFF_RUNNING)
      let loopback = (flags & IFF_LOOPBACK) != 0
      if up, !loopback, let addr = ptr.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) {
        let name = String(cString: ptr.pointee.ifa_name)
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
          let ip = String(cString: host)
          if ip.hasPrefix("192.168.") || ip.hasPrefix("10.") || ip.hasPrefix("172.") {
            if name == "en0" || name == "en1" { return ip }
            if fallback == nil { fallback = ip }
          }
        }
      }
      cursor = ptr.pointee.ifa_next
    }
    return fallback
  }

  var fixedURLString: String {
    "http://\(localHostName):\(Self.fixedPort)"
  }

  var backupIPURLString: String? {
    lanIPv4.map { "http://\($0):\(Self.fixedPort)" }
  }

  var pairingURLString: String {
    "\(fixedURLString)/?pair=\(pin)"
  }

  func qrCodeImage(size: CGFloat = 240) -> NSImage? {
    let filter = CIFilter.qrCodeGenerator()
    filter.message = Data(pairingURLString.utf8)
    filter.correctionLevel = "M"
    guard let output = filter.outputImage else { return nil }
    let scaleX = size / max(1, output.extent.width)
    let scaleY = size / max(1, output.extent.height)
    let scaled = output.transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
    let context = CIContext()
    guard let cg = context.createCGImage(scaled, from: scaled.extent) else { return nil }
    return NSImage(cgImage: cg, size: NSSize(width: size, height: size))
  }

  func start(attachedTo model: AppModel) {
    self.model = model
    guard !CommandLine.arguments.contains("--ui-smoke") else { return }
    guard listener == nil else { return }
    do {
      let params = NWParameters.tcp
      params.allowLocalEndpointReuse = true
      guard let port = NWEndpoint.Port(rawValue: Self.fixedPort) else { return }
      let listener = try NWListener(using: params, on: port)
      listener.stateUpdateHandler = { [weak self] state in
        Task { @MainActor [weak self] in
          guard let self else { return }
          switch state {
          case .ready:
            self.running = true
            self.lastError = nil
          case .failed(let error):
            self.running = false
            self.lastError = error.localizedDescription
          case .cancelled:
            self.running = false
          default:
            break
          }
        }
      }
      listener.newConnectionHandler = { [weak self] connection in
        self?.handleConnection(connection)
      }
      listener.start(queue: queue)
      self.listener = listener
    } catch {
      lastError = error.localizedDescription
    }
  }

  func stop() {
    listener?.cancel()
    listener = nil
    running = false
  }

  func regeneratePin() {
    pin = authStore.regeneratePin()
  }

  func revokeAllDevices() {
    authStore.revokeAll()
    pairedCount = authStore.pairedCount
    pin = authStore.regeneratePin()
  }

  nonisolated private func handleConnection(_ connection: NWConnection) {
    connection.start(queue: queue)
    var buffer = Data()
    func receiveMore() {
      connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, isComplete, error in
        guard let self else { connection.cancel(); return }
        if let data, !data.isEmpty {
          buffer.append(data)
        }
        if buffer.count > PhoneCompanionHTTP.maxRequestBytes {
          let resp = PhoneCompanionHTTP.json(["error": "request too large"], status: 413, reason: "Payload Too Large")
          connection.send(content: resp, completion: .contentProcessed { _ in connection.cancel() })
          return
        }
        if let request = PhoneCompanionHTTP.parse(buffer) {
          Task { @MainActor [weak self] in
            let response: Data
            if let self {
              response = await self.route(request)
            } else {
              response = PhoneCompanionHTTP.json(["error": "unavailable"], status: 503, reason: "Service Unavailable")
            }
            connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
          }
          return
        }
        if isComplete || error != nil {
          connection.cancel()
          return
        }
        receiveMore()
      }
    }
    receiveMore()
  }

  private func route(_ req: PhoneCompanionHTTPRequest) async -> Data {
    switch (req.method, req.path) {
    case ("GET", "/"), ("GET", "/index.html"), ("HEAD", "/"):
      return PhoneCompanionHTTP.response(
        contentType: "text/html; charset=utf-8",
        body: Data(Self.webAppHTML(fixedURL: fixedURLString).utf8)
      )
    case ("GET", "/manifest.json"):
      let manifest: [String: Any] = [
        "name": "MacTV 遥控器",
        "short_name": "MacTV",
        "start_url": "/",
        "display": "standalone",
        "background_color": "#0b0d12",
        "theme_color": "#0b0d12",
        "icons": [[
          "src": "/icon.svg",
          "sizes": "any",
          "type": "image/svg+xml",
          "purpose": "any maskable"
        ]]
      ]
      return PhoneCompanionHTTP.json(manifest)
    case ("GET", "/icon.svg"):
      return PhoneCompanionHTTP.response(contentType: "image/svg+xml; charset=utf-8", body: Data(Self.appIconSVG.utf8))
    case ("POST", "/api/pair"):
      guard let json = try? JSONSerialization.jsonObject(with: req.body) as? [String: Any],
        let supplied = json["pin"] as? String
      else {
        return PhoneCompanionHTTP.json(["ok": false, "error": "请输入 4 位配对码"], status: 400, reason: "Bad Request")
      }
      guard let token = authStore.issueToken(forPin: supplied) else {
        return PhoneCompanionHTTP.json(["ok": false, "error": "配对码不正确"], status: 403, reason: "Forbidden")
      }
      pairedCount = authStore.pairedCount
      return PhoneCompanionHTTP.json(["ok": true, "token": token, "host": fixedURLString])
    case ("GET", "/api/state"):
      let authorized = authStore.isAuthorized(token: req.bearerToken)
      guard authorized else {
        return PhoneCompanionHTTP.json(["authorized": false, "app": "MacTV"])
      }
      return PhoneCompanionHTTP.json(buildStatePayload())
    case ("POST", "/api/input"):
      guard authStore.isAuthorized(token: req.bearerToken) else {
        return PhoneCompanionHTTP.json(["ok": false, "error": "未配对"], status: 401, reason: "Unauthorized")
      }
      guard let json = try? JSONSerialization.jsonObject(with: req.body) as? [String: Any],
        let rawText = json["text"] as? String
      else {
        return PhoneCompanionHTTP.json(["ok": false, "error": "缺少输入内容"], status: 400, reason: "Bad Request")
      }
      let submit = (json["submit"] as? Bool) ?? true
      let message = model?.handleCompanionInput(rawText, submit: submit) ?? "已发送"
      return PhoneCompanionHTTP.json(["ok": true, "message": message])
    case ("POST", "/api/control"):
      guard authStore.isAuthorized(token: req.bearerToken) else {
        return PhoneCompanionHTTP.json(["ok": false, "error": "未配对"], status: 401, reason: "Unauthorized")
      }
      guard let json = try? JSONSerialization.jsonObject(with: req.body) as? [String: Any] else {
        return PhoneCompanionHTTP.json(["ok": false, "error": "请求无效"], status: 400, reason: "Bad Request")
      }
      if let vol = json["volume"] as? Double {
        model?.setPlaybackVolume(Float(vol))
        return PhoneCompanionHTTP.json(["ok": true, "volume": model?.playbackVolume ?? Float(vol)])
      }
      if let action = json["action"] as? String {
        model?.handleCompanionControl(action)
        return PhoneCompanionHTTP.json(["ok": true])
      }
      return PhoneCompanionHTTP.json(["ok": false, "error": "未知控制指令"], status: 400, reason: "Bad Request")
    case ("POST", "/api/assistant"):
      guard authStore.isAuthorized(token: req.bearerToken) else {
        return PhoneCompanionHTTP.json(["ok": false, "error": "未配对"], status: 401, reason: "Unauthorized")
      }
      guard let json = try? JSONSerialization.jsonObject(with: req.body) as? [String: Any],
            let prompt = (json["prompt"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
            !prompt.isEmpty else {
        return PhoneCompanionHTTP.json(["ok": false, "error": "缺少指令内容"], status: 400, reason: "Bad Request")
      }
      guard let model else {
        return PhoneCompanionHTTP.json(["ok": false, "error": "MacTV 不可用"], status: 503, reason: "Service Unavailable")
      }
      let result = await model.deepSeekHarness.runPrompt(prompt)
      return PhoneCompanionHTTP.json(["ok": result.ok, "reply": result.reply, "tools": result.tools])
    default:
      return PhoneCompanionHTTP.json(["error": "not found"], status: 404, reason: "Not Found")
    }
  }

  private func buildStatePayload() -> [String: Any] {
    guard let model else { return ["authorized": true] }
    let sectionName: String
    switch model.section {
    case .home: sectionName = "首页"
    case .library: sectionName = "影片库"
    case .bilibili: sectionName = model.moduleTitle
    case .extensions: sectionName = "应用"
    case .settings: sectionName = "设置"
    }
    return [
      "authorized": true,
      "app": "MacTV",
      "section": sectionName,
      "keyboardVisible": model.keyboardVisible,
      "keyboardTitle": model.keyboardTitle,
      "keyboardText": model.keyboardSecret ? "" : model.inputText,
      "keyboardSecret": model.keyboardSecret,
      "playing": model.playbackPresented,
      "playingTitle": model.playingItem?.title ?? "",
      "paused": model.paused,
      "volume": Double(model.playbackVolume)
    ]
  }

  private static let appIconSVG = """
  <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 512 512">
    <defs>
      <linearGradient id="bg" x1="0" y1="0" x2="1" y2="1">
        <stop offset="0%" stop-color="#1e293b"/>
        <stop offset="100%" stop-color="#0b0d12"/>
      </linearGradient>
    </defs>
    <rect width="512" height="512" rx="112" fill="url(#bg)"/>
    <rect x="78" y="116" width="356" height="232" rx="34" fill="none" stroke="#ffffff" stroke-width="26"/>
    <polygon points="222,182 320,232 222,282" fill="#ffffff"/>
    <line x1="186" y1="392" x2="326" y2="392" stroke="#ffffff" stroke-width="26" stroke-linecap="round"/>
  </svg>
  """

  private static func webAppHTML(fixedURL: String) -> String {
    """
    <!doctype html>
    <html lang="zh-CN">
    <head>
      <meta charset="utf-8"/>
      <meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1,user-scalable=no,viewport-fit=cover"/>
      <meta name="apple-mobile-web-app-capable" content="yes"/>
      <meta name="apple-mobile-web-app-status-bar-style" content="black-translucent"/>
      <meta name="apple-mobile-web-app-title" content="MacTV"/>
      <meta name="theme-color" content="#0b0d12"/>
      <link rel="manifest" href="/manifest.json"/>
      <link rel="apple-touch-icon" href="/icon.svg"/>
      <title>MacTV 遥控器</title>
      <style>
        :root { color-scheme: dark; --bg:#0b0d12; --card:#151923; --line:rgba(255,255,255,.10); --txt:#f5f7fa; --sub:#8f9bb3; --accent:#4da3ff; }
        * { box-sizing:border-box; -webkit-tap-highlight-color:transparent; }
        body { margin:0; font-family:-apple-system,BlinkMacSystemFont,"SF Pro Text","PingFang SC",sans-serif; background:var(--bg); color:var(--txt); padding:env(safe-area-inset-top) 16px calc(24px + env(safe-area-inset-bottom)); }
        .wrap { max-width:460px; margin:0 auto; }
        header { display:flex; align-items:center; justify-content:space-between; padding:14px 2px 12px; }
        .brand { font-size:22px; font-weight:700; letter-spacing:-.5px; }
        .pill { font-size:12px; padding:5px 10px; border-radius:999px; background:rgba(255,255,255,.08); color:var(--sub); }
        .pill.live { background:rgba(77,163,255,.18); color:#8cc6ff; }
        .card { background:var(--card); border:1px solid var(--line); border-radius:20px; padding:16px; margin-bottom:14px; }
        .banner { display:none; margin-bottom:12px; padding:10px 14px; border-radius:14px; background:rgba(77,163,255,.16); border:1px solid rgba(77,163,255,.35); font-size:14px; font-weight:600; color:#b8dcff; }
        .banner.show { display:block; }
        label { display:block; font-size:13px; color:var(--sub); margin-bottom:8px; }
        .row { display:flex; gap:8px; }
        input[type=text], input[type=password], input[type=tel] {
          width:100%; background:#0f131b; border:1px solid var(--line); color:var(--txt);
          border-radius:14px; padding:13px 14px; font-size:16px; outline:none;
        }
        input:focus { border-color:var(--accent); }
        button { border:0; border-radius:14px; background:rgba(255,255,255,.09); color:var(--txt); font-size:15px; font-weight:600; padding:13px 16px; cursor:pointer; }
        button:active { transform:scale(.97); opacity:.85; }
        button.primary { background:#ffffff; color:#0b0d12; white-space:nowrap; }
        .hint { font-size:12px; color:var(--sub); margin-top:9px; line-height:1.45; }
        .dpad { display:grid; grid-template-columns:repeat(3,1fr); gap:10px; max-width:260px; margin:8px auto 14px; }
        .dpad button { height:54px; font-size:18px; }
        .dpad .ok { background:#fff; color:#0b0d12; font-size:16px; }
        .bar { display:grid; grid-template-columns:repeat(3,1fr); gap:10px; }
        .bar button { padding:12px 8px; font-size:14px; }
        .vol { display:flex; align-items:center; gap:12px; margin-top:14px; }
        .vol input { flex:1; accent-color:#ffffff; }
        .toast { position:fixed; left:50%; bottom:calc(22px + env(safe-area-inset-bottom)); transform:translateX(-50%); background:rgba(255,255,255,.94); color:#0b0d12; padding:9px 16px; border-radius:999px; font-size:14px; font-weight:600; opacity:0; transition:opacity .2s; pointer-events:none; }
        .toast.show { opacity:1; }
        details summary { font-size:13px; color:var(--sub); cursor:pointer; }
        code { display:block; margin-top:8px; padding:10px; border-radius:10px; background:#0f131b; font-size:12px; color:#c8d3e6; word-break:break-all; }
      </style>
    </head>
    <body>
      <div class="wrap">
        <header>
          <div class="brand">MacTV</div>
          <div id="statusPill" class="pill">连接中…</div>
        </header>

        <div id="pairCard" class="card" style="display:none">
          <label>首次配对：请输入 MacTV 屏幕上显示的 4 位配对码</label>
          <div class="row">
            <input id="pinInput" type="tel" maxlength="4" placeholder="例如 4821" autocomplete="one-time-code"/>
            <button class="primary" onclick="pairManual()">配对</button>
          </div>
          <div class="hint">配对一次后会长期记住；建议点浏览器底部「分享 → 添加到主屏幕」，以后点图标直接输入，不用再扫码。</div>
        </div>

        <div id="mainApp" style="display:none">
          <div id="kbBanner" class="banner"></div>

          <div class="card">
            <label>DeepSeek AI 控制助手</label>
            <div class="row">
              <input id="aiInput" type="text" placeholder="说一句控制 MacTV（如：下一集 / 切到哔哩哔哩）" enterkeyhint="send"/>
              <button class="primary" id="aiSendBtn" onclick="sendAI()">执行</button>
            </div>
            <div id="aiReply" class="hint" style="display:none;color:var(--text);margin-top:10px;line-height:1.5"></div>
          </div>

          <div class="card">
            <label id="inputLabel">手机输入 / B 站链接直投电视</label>
            <div class="row">
              <input id="textInput" type="text" placeholder="输入片名、关键词，或粘贴 BV / B 站链接" enterkeyhint="send"/>
              <button class="primary" onclick="sendInput()">发送</button>
            </div>
            <div class="hint">支持 iPhone 语音听写与剪贴板粘贴；电视未打开搜索框时发送内容也会自动搜索或直接打开 B 站视频。</div>
          </div>

          <div class="card">
            <div class="dpad">
              <div></div><button onclick="ctrl('up')">▲</button><div></div>
              <button onclick="ctrl('left')">◀</button><button class="ok" onclick="ctrl('select')">确认</button><button onclick="ctrl('right')">▶</button>
              <div></div><button onclick="ctrl('down')">▼</button><div></div>
            </div>
            <div class="bar">
              <button onclick="ctrl('back')">返回</button>
              <button onclick="ctrl('home')">首页</button>
              <button onclick="ctrl('menu')">菜单</button>
            </div>
            <div class="bar" style="margin-top:10px">
              <button onclick="ctrl('seekBack')">↺ 10s</button>
              <button id="playBtn" onclick="ctrl('playPause')">播放/暂停</button>
              <button onclick="ctrl('seekForward')">↻ 10s</button>
            </div>
            <div class="vol">
              <span style="font-size:13px;color:var(--sub);width:44px">音量</span>
              <input id="volSlider" type="range" min="0" max="200" step="5" value="100" oninput="volLabel.textContent=this.value+'%'" onchange="setVol(this.value)"/>
              <span id="volLabel" style="font-size:13px;width:44px;text-align:right">100%</span>
            </div>
          </div>

          <div class="card">
            <details>
              <summary>添加到主屏幕 / iOS 快捷指令直推配置</summary>
              <div class="hint">固定服务地址：<b>\(fixedURL)</b><br/>在 Safari 点击底部分享按钮 →「添加到主屏幕」即可随时一键打开。<br/>如需在 B 站 App「分享 → 发送到 MacTV」，可在快捷指令里向下方地址 POST JSON <code>{"text":"&lt;分享链接&gt;"}</code> 并带上 Authorization 头：</div>
              <code id="shortcutCode"></code>
              <button style="margin-top:10px;width:100%" onclick="copyToken()">复制 Bearer Token</button>
            </details>
          </div>
        </div>
      </div>
      <div id="toast" class="toast"></div>

      <script>
        const TOKEN_KEY = 'mactv.companion.token';
        let token = localStorage.getItem(TOKEN_KEY) || '';
        let lastKbVisible = false;

        function showToast(msg) {
          const el = document.getElementById('toast');
          el.textContent = msg;
          el.classList.add('show');
          clearTimeout(el._t);
          el._t = setTimeout(() => el.classList.remove('show'), 2200);
        }

        async function api(path, body) {
          const headers = { 'Content-Type': 'application/json' };
          if (token) headers['Authorization'] = 'Bearer ' + token;
          const res = await fetch(path, body !== undefined ? { method: 'POST', headers, body: JSON.stringify(body) } : { headers });
          return await res.json();
        }

        async function doPair(pin) {
          const res = await api('/api/pair', { pin });
          if (res.ok && res.token) {
            token = res.token;
            localStorage.setItem(TOKEN_KEY, token);
            if (location.search.includes('pair=')) history.replaceState({}, '', '/');
            showToast('配对成功');
            renderAuth(true);
            poll();
          } else {
            showToast(res.error || '配对失败');
            renderAuth(false);
          }
        }

        function pairManual() {
          const pin = document.getElementById('pinInput').value.trim();
          if (pin.length !== 4) { showToast('请输入 4 位数字'); return; }
          doPair(pin);
        }

        function renderAuth(ok) {
          document.getElementById('pairCard').style.display = ok ? 'none' : 'block';
          document.getElementById('mainApp').style.display = ok ? 'block' : 'none';
          if (ok) {
            document.getElementById('shortcutCode').textContent = 'POST \(fixedURL)/api/input\\nAuthorization: Bearer ' + token;
          }
        }

        async function sendInput() {
          const box = document.getElementById('textInput');
          const text = box.value.trim();
          if (!text) return;
          const res = await api('/api/input', { text, submit: true });
          if (res.ok) {
            box.value = '';
            showToast(res.message || '已发送到电视');
            poll();
          } else {
            showToast(res.error || '发送失败');
          }
        }

        async function ctrl(action) {
          const res = await api('/api/control', { action });
          if (!res.ok) showToast(res.error || '指令失败');
        }

        async function setVol(pct) {
          await api('/api/control', { volume: Number(pct) / 100 });
        }

        function copyToken() {
          navigator.clipboard?.writeText('Bearer ' + token).then(() => showToast('已复制 Authorization 头'));
        }

        async function poll() {
          try {
            const st = await api('/api/state');
            const pill = document.getElementById('statusPill');
            if (!st.authorized) {
              pill.textContent = '未配对';
              pill.className = 'pill';
              renderAuth(false);
              return;
            }
            renderAuth(true);
            pill.textContent = st.playing ? ('播放中 · ' + (st.playingTitle || '视频')) : ('已连接 · ' + (st.section || 'MacTV'));
            pill.className = 'pill live';
            const banner = document.getElementById('kbBanner');
            const box = document.getElementById('textInput');
            if (st.keyboardVisible) {
              banner.textContent = '电视正在等待输入：' + (st.keyboardTitle || '搜索');
              banner.classList.add('show');
              box.type = st.keyboardSecret ? 'password' : 'text';
              if (!lastKbVisible) { box.focus(); }
            } else {
              banner.classList.remove('show');
              box.type = 'text';
            }
            lastKbVisible = !!st.keyboardVisible;
            if (typeof st.volume === 'number' && document.activeElement !== document.getElementById('volSlider')) {
              const v = Math.round(st.volume * 100);
              document.getElementById('volSlider').value = v;
              document.getElementById('volLabel').textContent = v + '%';
            }
          } catch (_) {
            const pill = document.getElementById('statusPill');
            pill.textContent = '等待 MacTV…';
            pill.className = 'pill';
          }
        }

        document.getElementById('textInput').addEventListener('keydown', e => {
          if (e.key === 'Enter') { e.preventDefault(); sendInput(); }
        });

        async function sendAI() {
          const inp = document.getElementById('aiInput');
          const btn = document.getElementById('aiSendBtn');
          const box = document.getElementById('aiReply');
          const prompt = (inp.value || '').trim();
          if (!prompt) return;
          btn.disabled = true; btn.textContent = '执行中…';
          box.style.display = 'block'; box.textContent = 'DeepSeek Harness 正在执行…';
          try {
            const res = await fetch('/api/assistant', {
              method: 'POST',
              headers: { 'Content-Type': 'application/json', 'Authorization': 'Bearer ' + token },
              body: JSON.stringify({ prompt })
            });
            const data = await res.json();
            const tools = Array.isArray(data.tools) && data.tools.length ? ('[' + data.tools.join(' · ') + '] ') : '';
            box.textContent = tools + (data.reply || data.error || '已完成');
            if (data.ok) inp.value = '';
          } catch (e) {
            box.textContent = '请求失败，请检查局域网连接';
          } finally {
            btn.disabled = false; btn.textContent = '执行';
          }
        }
        document.getElementById('aiInput')?.addEventListener('keydown', (e) => { if (e.key === 'Enter') sendAI(); });

        (async function init() {
          const params = new URLSearchParams(location.search);
          const urlPin = params.get('pair');
          if (urlPin && !token) {
            await doPair(urlPin);
          } else if (urlPin && token) {
            history.replaceState({}, '', '/');
            await poll();
          } else {
            await poll();
          }
          setInterval(poll, 1400);
        })();
      </script>
    </body>
    </html>
    """
  }
}

struct PhoneCompanionPanel: View {
  @ObservedObject var model: AppModel
  @ObservedObject var service: PhoneCompanionService

  var body: some View {
    ZStack {
      TVPopupBackdrop()
      VStack(alignment: .leading, spacing: 24) {
        HStack {
          Label(L("手机遥控与输入"), systemImage: "iphone.gen3.radiowaves.left.and.right")
            .font(.system(size: 30, weight: .bold))
          Spacer()
        }

        HStack(spacing: 34) {
          VStack(spacing: 12) {
            if let qr = service.qrCodeImage(size: 220) {
              Image(nsImage: qr)
                .interpolation(.none)
                .resizable()
                .frame(width: 210, height: 210)
                .padding(14)
                .background(.white, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            }
            Text(L("配对码：") + service.pin)
              .font(.system(size: 18, weight: .semibold, design: .monospaced))
              .foregroundStyle(.secondary)
          }

          VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
              Circle()
                .fill(service.running ? Color.green : Color.orange)
                .frame(width: 10, height: 10)
              Text(service.running ? L("固定服务运行中") : (service.lastError ?? L("服务未启动")))
                .font(.system(size: 18, weight: .semibold))
            }
            VStack(alignment: .leading, spacing: 6) {
              Text(L("固定访问地址")).font(.system(size: 14)).foregroundStyle(.secondary)
              Text(service.fixedURLString)
                .font(.system(size: 22, weight: .bold, design: .monospaced))
              if let ipURL = service.backupIPURLString {
                Text(L("局域网备用：") + ipURL)
                  .font(.system(size: 15, design: .monospaced))
                  .foregroundStyle(.secondary)
              }
            }
            Text(L("首次用手机扫码打开并「添加到主屏幕」，以后点手机图标即可直接输入搜索、推送 B 站链接或遥控播放，无需重复扫码。"))
              .font(.system(size: 15))
              .foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
            Text(L("已配对手机：\(service.pairedCount) 台"))
              .font(.system(size: 15, weight: .medium))
              .foregroundStyle(.secondary)

            HStack(spacing: 12) {
              TVButton(
                selected: service.panelSelection == 0,
                action: { service.regeneratePin(); model.showToast(L("已刷新配对码")) },
                hover: { service.panelSelection = 0 }
              ) {
                Label(L("刷新配对码"), systemImage: "arrow.clockwise")
                  .font(.system(size: 17, weight: .semibold))
                  .padding(.horizontal, 18).frame(height: 48)
                  .background(.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
              }
              TVButton(
                selected: service.panelSelection == 1,
                action: { service.revokeAllDevices(); model.showToast(L("已解绑所有手机")) },
                hover: { service.panelSelection = 1 }
              ) {
                Label(L("解绑全部手机"), systemImage: "iphone.slash")
                  .font(.system(size: 17, weight: .semibold))
                  .foregroundStyle(.red.opacity(0.92))
                  .padding(.horizontal, 18).frame(height: 48)
                  .background(.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
              }
            }.padding(.top, 4)
          }
        }
      }
      .padding(34)
      .frame(width: 900)
      .tvPopupSurface(radius: 28)
    }
  }
}
