import AVFoundation
import Foundation
import MTVCore
import Network
import os

/// Local IPv4 loopback HLS proxy for header/cookie-authenticated .m3u8 streams.
/// Enforces allowed playback domains, never leaks cookies across unrelated hosts,
/// and binds strictly to 127.0.0.1 with an ephemeral per-session nonce.
final class RemoteHLSStream: @unchecked Sendable {
  let asset: AVURLAsset
  let port: UInt16
  private let server: HLSLoopbackProxy

  private init(asset: AVURLAsset, port: UInt16, server: HLSLoopbackProxy) {
    self.asset = asset
    self.port = port
    self.server = server
  }

  static func prepare(request: RemotePlaybackRequest) async throws -> RemoteHLSStream {
    let proxy = HLSLoopbackProxy(policy: request)
    do {
      let (port, entryPath) = try await proxy.start()
      try Task.checkCancellation()
      let url = URL(string: "http://127.0.0.1:\(port)\(entryPath)")!
      let asset = AVURLAsset(url: url, options: [
        AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions([.forbidCrossSiteReference, .forbidRemoteReferenceToLocal]).rawValue
      ])
      return RemoteHLSStream(asset: asset, port: port, server: proxy)
    } catch {
      proxy.cancel()
      throw error
    }
  }

  func cancel() {
    asset.cancelLoading()
    server.cancel()
  }

  deinit { cancel() }
}

private final class HLSLoopbackProxy: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
  private struct Route: Sendable {
    let url: URL
    let isPlaylist: Bool
  }
  private struct RegistryState: Sendable {
    var pathToRoute: [String: Route] = [:]
    var urlToPath: [String: String] = [:]
    var nextID: Int = 1
  }

  private let policy: RemotePlaybackRequest
  private let nonce = UUID().uuidString.lowercased()
  private let queue = DispatchQueue(label: "local.mtv.preview.hls-proxy")
  private let registry = OSAllocatedUnfairLock<RegistryState>(initialState: RegistryState())
  private var listener: NWListener?
  private var connections: [UUID: NWConnection] = [:]
  private var expectedHost = ""
  private var closed = false
  private var startup: CheckedContinuation<(UInt16, String), Error>?
  private lazy var session: URLSession = {
    let cfg = URLSessionConfiguration.ephemeral
    cfg.httpCookieStorage = nil
    cfg.httpShouldSetCookies = false
    cfg.urlCredentialStorage = nil
    cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
    cfg.timeoutIntervalForRequest = 15
    cfg.timeoutIntervalForResource = 45
    cfg.httpMaximumConnectionsPerHost = 6
    return URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
  }()

  init(policy: RemotePlaybackRequest) {
    self.policy = policy
    super.init()
  }

  private func register(url: URL, isPlaylist: Bool) throws -> String {
    let key = url.absoluteString
    return try registry.withLock { state in
      if let existing = state.urlToPath[key] { return existing }
      guard state.pathToRoute.count < 20_000 else {
        throw MTVError.message("HLS 分片数量超出安全限制")
      }
      let ext = isPlaylist ? "m3u8" : (url.pathExtension.isEmpty ? "seg" : String(url.pathExtension.lowercased().prefix(8)))
      let path = "/\(nonce)/r\(state.nextID).\(ext)"
      state.nextID += 1
      state.pathToRoute[path] = Route(url: url, isPlaylist: isPlaylist)
      state.urlToPath[key] = path
      return path
    }
  }

  private func lookup(_ path: String) -> Route? {
    registry.withLock { $0.pathToRoute[path] }
  }

  func start() async throws -> (UInt16, String) {
    let entryPath = try register(url: policy.url, isPlaylist: true)
    return try await withTaskCancellationHandler(operation: {
      try await withCheckedThrowingContinuation { continuation in
        queue.async { [self] in
          guard !closed, listener == nil else {
            continuation.resume(throwing: CancellationError())
            return
          }
          do {
            let params = NWParameters.tcp
            params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
            let listener = try NWListener(using: params, on: .any)
            self.listener = listener
            self.startup = continuation
            listener.stateUpdateHandler = { [weak self] state in
              guard let self else { return }
              switch state {
              case .ready:
                guard let port = self.listener?.port?.rawValue else { return }
                self.expectedHost = "127.0.0.1:\(port)"
                self.startup?.resume(returning: (port, entryPath))
                self.startup = nil
              case .failed(let error):
                self.startup?.resume(throwing: error)
                self.startup = nil
                self.cancel()
              default: break
              }
            }
            listener.newConnectionHandler = { [weak self] conn in self?.accept(conn) }
            listener.start(queue: queue)
          } catch {
            continuation.resume(throwing: error)
          }
        }
      }
    }, onCancel: { self.cancel() })
  }

  func cancel() {
    queue.async { [self] in
      guard !closed else { return }
      closed = true
      startup?.resume(throwing: CancellationError())
      startup = nil
      listener?.cancel()
      listener = nil
      for conn in connections.values { conn.cancel() }
      connections.removeAll()
      session.invalidateAndCancel()
    }
  }

  private func accept(_ conn: NWConnection) {
    guard !closed, connections.count < 16 else { conn.cancel(); return }
    let id = UUID()
    connections[id] = conn
    conn.stateUpdateHandler = { [weak self] state in
      if case .cancelled = state { self?.connections.removeValue(forKey: id) }
      else if case .failed = state { self?.connections.removeValue(forKey: id) }
    }
    conn.start(queue: queue)
    receive(id: id, conn: conn, buffer: Data())
  }

  private func receive(id: UUID, conn: NWConnection, buffer: Data) {
    conn.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, complete, error in
      guard let self, !self.closed else { conn.cancel(); return }
      var acc = buffer
      if let data { acc.append(data) }
      guard acc.count <= 16_384, error == nil else { conn.cancel(); return }
      if let marker = acc.range(of: Data("\r\n\r\n".utf8)) {
        let headerData = acc[..<marker.upperBound]
        Task { await self.handle(conn: conn, headerData: Data(headerData)) }
        return
      }
      if complete { conn.cancel(); return }
      self.receive(id: id, conn: conn, buffer: acc)
    }
  }

  private func parseRequest(_ data: Data) throws -> (path: String, range: String?) {
    guard let text = String(data: data, encoding: .ascii), text.hasSuffix("\r\n\r\n") else {
      throw MTVError.message("无效的本地 HLS 请求")
    }
    let lines = text.components(separatedBy: "\r\n")
    let parts = lines[0].split(separator: " ", omittingEmptySubsequences: false)
    guard parts.count == 3, parts[0] == "GET", ["HTTP/1.1", "HTTP/1.0"].contains(parts[2]),
      parts[1].hasPrefix("/\(nonce)/"), parts[1].utf8.count <= 256,
      !parts[1].contains(".."), !parts[1].contains("?")
    else { throw MTVError.message("未授权的本地 HLS 路径") }
    var headers: [String: String] = [:]
    for line in lines.dropFirst() where !line.isEmpty {
      guard let idx = line.firstIndex(of: ":") else { throw MTVError.message("无效请求头") }
      let name = line[..<idx].lowercased()
      headers[name] = line[line.index(after: idx)...].trimmingCharacters(in: .whitespaces)
    }
    guard headers["host"] == expectedHost, headers["origin"] == nil, headers["cookie"] == nil else {
      throw MTVError.message("本地 HLS 请求来源不符")
    }
    return (String(parts[1]), headers["range"])
  }

  private func handle(conn: NWConnection, headerData: Data) async {
    do {
      let (path, range) = try parseRequest(headerData)
      guard let route = lookup(path) else {
        try await sendStatus(conn, code: 404, message: "Not Found")
        conn.cancel()
        return
      }
      var req = try policy.nativeRequest(for: route.url)
      if !route.isPlaylist, let range {
        req.setValue(range, forHTTPHeaderField: "Range")
      }
      let (data, response) = try await session.data(for: req)
      guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 502
        try await sendStatus(conn, code: status, message: "Bad Gateway")
        conn.cancel()
        return
      }
      if route.isPlaylist {
        guard let raw = String(data: data, encoding: .utf8) else {
          try await sendStatus(conn, code: 502, message: "Invalid Playlist")
          conn.cancel()
          return
        }
        let rewritten = try HLSPlaylistRewriter.rewrite(
          playlist: raw,
          baseURL: http.url ?? route.url,
          allowedDomains: policy.domains,
          register: { url, isList in try self.register(url: url, isPlaylist: isList) }
        )
        let body = Data(rewritten.utf8)
        let header = "HTTP/1.1 200 OK\r\nContent-Type: application/vnd.apple.mpegurl\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
        try await send(conn, Data(header.utf8))
        try await send(conn, body)
      } else {
        let statusLine = http.statusCode == 206 ? "206 Partial Content" : "200 OK"
        let mime = http.mimeType ?? "video/mp2t"
        var header = "HTTP/1.1 \(statusLine)\r\nContent-Type: \(mime)\r\nContent-Length: \(data.count)\r\nAccept-Ranges: bytes\r\nCache-Control: no-store\r\nConnection: close\r\n"
        if http.statusCode == 206, let cr = http.value(forHTTPHeaderField: "Content-Range") {
          header += "Content-Range: \(cr)\r\n"
        }
        header += "\r\n"
        try await send(conn, Data(header.utf8))
        try await send(conn, data)
      }
      conn.cancel()
    } catch {
      _ = try? await sendStatus(conn, code: 502, message: "Proxy Error")
      conn.cancel()
    }
  }

  private func sendStatus(_ conn: NWConnection, code: Int, message: String) async throws {
    let header = "HTTP/1.1 \(code) \(message)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
    try await send(conn, Data(header.utf8))
  }

  private func send(_ conn: NWConnection, _ data: Data) async throws {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      conn.send(content: data, completion: .contentProcessed { error in
        if let error { continuation.resume(throwing: error) } else { continuation.resume() }
      })
    }
  }

  func urlSession(_ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping (URLRequest?) -> Void) {
    guard let target = request.url, policy.permits(target),
      var sanitized = try? policy.nativeRequest(for: target)
    else {
      completionHandler(nil)
      return
    }
    if let range = task.originalRequest?.value(forHTTPHeaderField: "Range") {
      sanitized.setValue(range, forHTTPHeaderField: "Range")
    }
    completionHandler(sanitized)
  }
}
