import AppKit
import Darwin
import MTVCore

/// In-app maintenance only: no scheduler, no filesystem writes to media, no
/// selection dialogs. Existing index stays visible while a bounded scan runs.
@MainActor final class LibraryMaintenance {
  private var refreshTask: Task<Void, Never>?
  private var enrichmentTask: Task<Void, Never>?
  private var watcherSource: DispatchSourceFileSystemObject?
  private var watcherFD: Int32 = -1
  private var watcherRoot: String = ""
  private var watcherDebounceTask: Task<Void, Never>?
  private var observers: [NSObjectProtocol] = []
  private var attempts: [String: Date] = [:]
  private var failedAttempts: [String: Date] = [:]
  private var generation = UUID()
  private var lastScan = Date.distantPast

  func start(model: AppModel) {
    guard !CommandLine.arguments.contains("--ui-smoke") else { return }
    stop()
    startDirectoryWatcher(model: model)
    refreshTask = Task { [weak self, weak model] in
      while !Task.isCancelled {
        do { try await Task.sleep(for: .seconds(60)) } catch { return }
        guard let self, let model else { return }
        self.startDirectoryWatcher(model: model)
        self.refresh(model: model)
      }
    }
    for name in [NSWorkspace.didMountNotification, NSWorkspace.didWakeNotification, NSWorkspace.didUnmountNotification] {
      observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self, weak model] _ in
        Task { @MainActor in
          if let model {
            self?.startDirectoryWatcher(model: model)
            self?.refresh(model: model)
          }
        }
      })
    }
    observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self, weak model] _ in
      Task { @MainActor in if let model { self?.refresh(model: model) } }
    })
  }

  private func startDirectoryWatcher(model: AppModel) {
    let root = model.mediaRoot
    guard !root.isEmpty else { stopDirectoryWatcher(); return }
    if watcherSource != nil && watcherRoot == root { return }
    stopDirectoryWatcher()
    let fd = open(root, O_EVTONLY)
    guard fd >= 0 else { return }
    let source = DispatchSource.makeFileSystemObjectSource(
      fileDescriptor: fd,
      eventMask: [.write, .extend, .rename, .delete, .link],
      queue: .main
    )
    source.setEventHandler { [weak self, weak model] in
      Task { @MainActor in
        guard let self, let model else { return }
        self.watcherDebounceTask?.cancel()
        self.watcherDebounceTask = Task { @MainActor [weak self, weak model] in
          do { try await Task.sleep(for: .seconds(2)) } catch { return }
          guard let self, let model else { return }
          self.lastScan = .distantPast
          self.refresh(model: model)
        }
      }
    }
    source.setCancelHandler {
      close(fd)
    }
    watcherFD = fd
    watcherRoot = root
    watcherSource = source
    source.resume()
  }

  private func stopDirectoryWatcher() {
    watcherDebounceTask?.cancel()
    watcherDebounceTask = nil
    watcherSource?.cancel()
    watcherSource = nil
    watcherFD = -1
    watcherRoot = ""
  }

  func refresh(model: AppModel) {
    guard !model.mediaRoot.isEmpty, !model.libraryRefreshing, !model.playbackPresented,
      !model.preparingPlayback, !model.needsSMBReconnect,
      Date().timeIntervalSince(lastScan) >= 15 else { return }
    lastScan = Date()
    launchLog.notice("Automatic library refresh requested")
    model.scanLibrary(showFailure: false)
  }

  func sourceChanged() {
    generation = UUID(); enrichmentTask?.cancel(); enrichmentTask = nil
    stopDirectoryWatcher()
    attempts = [:]; failedAttempts = [:]; lastScan = .distantPast
  }

  func enrich(model: AppModel) {
    guard !CommandLine.arguments.contains("--ui-smoke"), enrichmentTask == nil else { return }
    let now = Date()
    attempts = attempts.filter { now.timeIntervalSince($0.value) < 3600 }
    failedAttempts = failedAttempts.filter { now.timeIntervalSince($0.value) < 120 }
    let source = model.mediaRoot, attempt = generation
    let targets: [AutomaticMetadataTarget]
    do {
      targets = AutomaticMetadata.targets(files: model.libraryFilesForMaintenance, matches: try model.metadataStore.load()).filter {
        now.timeIntervalSince(attempts[$0.id] ?? .distantPast) >= 3600
          && now.timeIntervalSince(failedAttempts[$0.id] ?? .distantPast) >= 120
      }
    } catch { return }
    guard !targets.isEmpty else { return }
    let client = model.metadata.client, tokenStore = model.metadata.tokenStore
    enrichmentTask = Task { [weak self, weak model] in
      defer { if self?.generation == attempt { self?.enrichmentTask = nil } }
      let token = try? await Task.detached { try tokenStore.load() }.value
      for target in targets {
        guard !Task.isCancelled, let self, let model, self.generation == attempt,
          model.mediaRoot == source else { return }
        // Do not compete with playback for bandwidth or disk access. Next scan
        // will continue the unfinished batch without showing a modal sheet.
        guard !model.playbackPresented else { return }
        if target.kind == .movie, token == nil { continue }
        do {
          let match = try await AutomaticMetadata.resolve(target: target, client: client, token: token)
          guard !Task.isCancelled, self.generation == attempt, model.mediaRoot == source else { return }
          self.attempts[target.id] = Date()
          self.failedAttempts.removeValue(forKey: target.id)
          if let match {
            _ = try model.automaticMetadata.onMatch?(target.item, match)
          }
        } catch {
          // Transient network errors use short 2-minute backoff instead of 1-hour lockout
          self.failedAttempts[target.id] = Date()
          launchLog.notice("Background poster lookup failed; short retry deferred")
          if case MTVError.rateLimited = error { break }
        }
        do { try await Task.sleep(for: .milliseconds(600)) } catch { return }
      }
    }
  }

  func stop() {
    refreshTask?.cancel(); refreshTask = nil
    sourceChanged()
    for observer in observers {
      NotificationCenter.default.removeObserver(observer)
      NSWorkspace.shared.notificationCenter.removeObserver(observer)
    }
    observers = []
  }
}
