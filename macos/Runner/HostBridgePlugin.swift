import AppKit
import Darwin
@preconcurrency import FlutterMacOS
import Quartz
import UniformTypeIdentifiers
@preconcurrency import UserNotifications

final class QuickLookPreviewController: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
  var previewURLs: [URL] = []
  var currentPreviewItemIndex: Int = 0

  var previewURL: URL? {
    get {
      guard previewURLs.indices.contains(currentPreviewItemIndex) else {
        return previewURLs.first
      }
      return previewURLs[currentPreviewItemIndex]
    }
    set {
      if let url = newValue {
        previewURLs = [url]
        currentPreviewItemIndex = 0
      } else {
        previewURLs = []
        currentPreviewItemIndex = 0
      }
    }
  }

  func updatePreviewURLs(_ urls: [URL], initialIndex: Int = 0) {
    previewURLs = urls
    if urls.isEmpty {
      currentPreviewItemIndex = 0
    } else {
      currentPreviewItemIndex = min(max(0, initialIndex), urls.count - 1)
    }
  }

  func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
    return previewURLs.count
  }

  func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
    guard previewURLs.indices.contains(index) else { return nil }
    return previewURLs[index] as NSURL
  }

  func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
    guard let event = event, event.type == .keyDown, previewURLs.count > 1 else {
      return false
    }
    if let panel = panel {
      let panelIndex = MainActor.assumeIsolated { panel.currentPreviewItemIndex }
      if previewURLs.indices.contains(panelIndex) {
        currentPreviewItemIndex = panelIndex
      }
    }
    switch event.keyCode {
    case 123, 126:  // Left Arrow, Up Arrow
      if currentPreviewItemIndex > 0 {
        currentPreviewItemIndex -= 1
        if let panel {
          let index = currentPreviewItemIndex
          MainActor.assumeIsolated {
            panel.currentPreviewItemIndex = index
          }
        }
      }
      return true
    case 124, 125:  // Right Arrow, Down Arrow
      if currentPreviewItemIndex < previewURLs.count - 1 {
        currentPreviewItemIndex += 1
        if let panel {
          let index = currentPreviewItemIndex
          MainActor.assumeIsolated {
            panel.currentPreviewItemIndex = index
          }
        }
      }
      return true
    default:
      return false
    }
  }
}

final class MenuSelectionTarget: NSObject {
  var selectedValue: String?

  @objc func handleMenuItem(_ sender: NSMenuItem) {
    selectedValue = sender.representedObject as? String
  }
}

private final class NotificationObserverBag: @unchecked Sendable {
  private let center: NotificationCenter
  private let lock = NSLock()
  private var observers: [NSObjectProtocol] = []

  init(center: NotificationCenter = .default) {
    self.center = center
  }

  func replace(with newObservers: [NSObjectProtocol]) {
    lock.lock()
    let previous = observers
    observers = newObservers
    lock.unlock()
    for observer in previous {
      center.removeObserver(observer)
    }
  }

  func removeAll() {
    lock.lock()
    let previous = observers
    observers.removeAll()
    lock.unlock()
    for observer in previous {
      center.removeObserver(observer)
    }
  }

  deinit {
    removeAll()
  }
}

@MainActor
final class WindowActiveStreamHandler: NSObject, FlutterStreamHandler {
  private weak var window: NSWindow?
  private var eventSink: FlutterEventSink?
  private let observerBag = NotificationObserverBag()

  init(window: NSWindow?) {
    self.window = window
    super.init()
  }

  nonisolated func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    nonisolated(unsafe) let sink = events
    return MainActor.assumeIsolated {
      removeObservers()
      self.eventSink = sink
      let center = NotificationCenter.default
      let becomeKey = center.addObserver(
        forName: NSWindow.didBecomeKeyNotification,
        object: window,
        queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated {
          self?.eventSink?(true)
        }
      }
      let resignKey = center.addObserver(
        forName: NSWindow.didResignKeyNotification,
        object: window,
        queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated {
          self?.eventSink?(false)
        }
      }
      observerBag.replace(with: [becomeKey, resignKey])
      DispatchQueue.main.async { [weak self] in
        guard let self = self else { return }
        self.eventSink?(self.window?.isKeyWindow ?? true)
      }
      return nil
    }
  }

  nonisolated func onCancel(withArguments arguments: Any?) -> FlutterError? {
    MainActor.assumeIsolated {
      dispose()
      return nil
    }
  }

  func dispose() {
    removeObservers()
    eventSink = nil
  }

  nonisolated func removeObservers() {
    observerBag.removeAll()
  }

  deinit {
    removeObservers()
  }
}

/// Reports what the Window menu items have to know: whether the window is in
/// full screen, zoomed between its own size and the visible frame, or sitting in
/// a fill or tile.
@MainActor
final class WindowStateStreamHandler: NSObject, FlutterStreamHandler {
  private weak var window: NSWindow?
  private var eventSink: FlutterEventSink?
  private let observerBag = NotificationObserverBag()

  init(window: NSWindow?) {
    self.window = window
    super.init()
  }

  nonisolated func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    nonisolated(unsafe) let sink = events
    return MainActor.assumeIsolated {
      removeObservers()
      self.eventSink = sink
      let center = NotificationCenter.default
      let added = [
        MainFlutterWindow.windowStateDidChange,
        NSWindow.didResizeNotification,
        NSWindow.didMoveNotification,
        NSWindow.didEndLiveResizeNotification,
      ].map { name in
        center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
          MainActor.assumeIsolated {
            self?.emit()
          }
        }
      }
      observerBag.replace(with: added)
      DispatchQueue.main.async { [weak self] in
        self?.emit()
      }
      return nil
    }
  }

  nonisolated func onCancel(withArguments arguments: Any?) -> FlutterError? {
    MainActor.assumeIsolated {
      dispose()
      return nil
    }
  }

  func dispose() {
    removeObservers()
    eventSink = nil
  }

  private func emit() {
    let state = self.state()
    eventSink?(state.dictionary)
  }

  private func state() -> WindowStateSnapshot {
    guard let window else {
      return WindowStateSnapshot(arrangement: nil, isZoomed: false, isFullScreen: false)
    }
    if let glassWindow = window as? MainFlutterWindow {
      return glassWindow.windowState
    }
    return WindowStateSnapshot(
      arrangement: nil,
      isZoomed: false,
      isFullScreen: window.styleMask.contains(.fullScreen)
    )
  }

  nonisolated func removeObservers() {
    observerBag.removeAll()
  }

  deinit {
    removeObservers()
  }
}

@MainActor
final class AccentColorStreamHandler: NSObject, FlutterStreamHandler {
  private let useDisplayP3: Bool
  private var eventSink: FlutterEventSink?
  private let observerBag = NotificationObserverBag()

  init(useDisplayP3: Bool) {
    self.useDisplayP3 = useDisplayP3
    super.init()
  }

  nonisolated func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    nonisolated(unsafe) let sink = events
    return MainActor.assumeIsolated {
      self.eventSink = sink
      removeObserver()
      let added = NotificationCenter.default.addObserver(
        forName: NSColor.systemColorsDidChangeNotification,
        object: nil,
        queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated {
          self?.emitCurrentAccentColor()
        }
      }
      observerBag.replace(with: [added])
      emitCurrentAccentColor()
      return nil
    }
  }

  nonisolated func onCancel(withArguments arguments: Any?) -> FlutterError? {
    MainActor.assumeIsolated {
      dispose()
      return nil
    }
  }

  func dispose() {
    removeObserver()
    eventSink = nil
  }

  nonisolated func removeObserver() {
    observerBag.removeAll()
  }

  private func emitCurrentAccentColor() {
    if useDisplayP3 {
      eventSink?(HostBridgePlugin.currentAccentColorP3())
    } else {
      eventSink?(HostBridgePlugin.currentAccentColorArgb())
    }
  }

  deinit {
    removeObserver()
  }
}

// Flutter's macOS embedder never forwards these preferences, so the Dart side
// reads them here and injects them into MediaQuery.
struct AccessibilityDisplaySettings: Equatable {
  var increaseContrast: Bool
  var reduceMotion: Bool
  var reduceTransparency: Bool
  var differentiateWithoutColor: Bool

  static func current(_ workspace: NSWorkspace = .shared) -> AccessibilityDisplaySettings {
    AccessibilityDisplaySettings(
      increaseContrast: workspace.accessibilityDisplayShouldIncreaseContrast,
      reduceMotion: workspace.accessibilityDisplayShouldReduceMotion,
      reduceTransparency: workspace.accessibilityDisplayShouldReduceTransparency,
      differentiateWithoutColor: workspace.accessibilityDisplayShouldDifferentiateWithoutColor
    )
  }

  var payload: [String: Bool] {
    [
      "increaseContrast": increaseContrast,
      "reduceMotion": reduceMotion,
      "reduceTransparency": reduceTransparency,
      "differentiateWithoutColor": differentiateWithoutColor,
    ]
  }
}

@MainActor
final class AccessibilityDisplayStreamHandler: NSObject, FlutterStreamHandler {
  nonisolated private let notificationCenter: NotificationCenter
  private let readSettings: () -> AccessibilityDisplaySettings
  private var eventSink: FlutterEventSink?
  private let observerBag: NotificationObserverBag

  init(
    notificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
    readSettings: @escaping () -> AccessibilityDisplaySettings = { .current() }
  ) {
    self.notificationCenter = notificationCenter
    self.readSettings = readSettings
    self.observerBag = NotificationObserverBag(center: notificationCenter)
    super.init()
  }

  nonisolated func onListen(withArguments _: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    nonisolated(unsafe) let sink = events
    return MainActor.assumeIsolated {
      removeObserver()
      eventSink = sink
      let added = notificationCenter.addObserver(
        forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
        object: nil,
        queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated {
          self?.emitCurrentSettings()
        }
      }
      observerBag.replace(with: [added])
      emitCurrentSettings()
      return nil
    }
  }

  nonisolated func onCancel(withArguments _: Any?) -> FlutterError? {
    MainActor.assumeIsolated {
      dispose()
      return nil
    }
  }

  func dispose() {
    removeObserver()
    eventSink = nil
  }

  nonisolated func removeObserver() {
    observerBag.removeAll()
  }

  private func emitCurrentSettings() {
    eventSink?(readSettings().payload)
  }

  deinit {
    removeObserver()
  }
}

// Keep potentially stalled network and FUSE reads away from local files.  The
// mount table is read with MNT_NOWAIT so classification does not probe a mount.
final class ThumbnailVideoLanes {
  private let local: OperationQueue
  private let mounted: OperationQueue
  private let riskyMounts: () -> [String]

  init(name: String, riskyMounts: @escaping () -> [String] = ThumbnailVideoLanes.currentRiskyMounts) {
    local = HostBridgePlugin.makeLane("\(name).local", width: 2)
    mounted = HostBridgePlugin.makeLane("\(name).mounted", width: 2)
    self.riskyMounts = riskyMounts
  }

  func addOperation(
    videoPath: String, mountBacked: Bool = false, _ operation: @escaping @Sendable () -> Void
  ) {
    let path = URL(fileURLWithPath: videoPath).standardizedFileURL.path
    let onRiskyMount = mountBacked || riskyMounts().contains { root in
      let normalized = URL(fileURLWithPath: root).standardizedFileURL.path
      return path == normalized || path.hasPrefix(normalized == "/" ? "/" : normalized + "/")
    }
    (onRiskyMount ? mounted : local).addOperation(operation)
  }

  func cancelAllOperations() {
    local.cancelAllOperations()
    mounted.cancelAllOperations()
  }

  static func currentRiskyMounts() -> [String] {
    var mounts: UnsafeMutablePointer<statfs>?
    let count = getmntinfo_r_np(&mounts, MNT_NOWAIT)
    defer {
      if let mounts {
        free(mounts)
      }
    }
    guard count > 0, let mounts else { return ["/"] }
    return (0..<Int(count)).compactMap { index in
      var entry = mounts[index]
      let typeCapacity = MemoryLayout.size(ofValue: entry.f_fstypename)
      let type = withUnsafePointer(to: &entry.f_fstypename) {
        $0.withMemoryRebound(to: CChar.self, capacity: typeCapacity) {
          String(cString: $0)
        }
      }
      guard (entry.f_flags & UInt32(MNT_LOCAL)) == 0 || type.lowercased().contains("fuse") else {
        return nil
      }
      let pathCapacity = MemoryLayout.size(ofValue: entry.f_mntonname)
      return withUnsafePointer(to: &entry.f_mntonname) {
        $0.withMemoryRebound(to: CChar.self, capacity: pathCapacity) {
          String(cString: $0)
        }
      }
    }
  }
}

/// Serializes and coalesces `NSWorkspace.shared.open` calls for external media
/// players (such as IINA) so concurrent `odoc` AppleEvents cannot deadlock the
/// target player's main thread during cold launch or simultaneous opens.
final class PlayerOpenCoordinator {
  typealias OpenHandler = (
    _ urls: [URL],
    _ appURL: URL?,
    _ completion: @escaping (Bool) -> Void
  ) -> Void
  typealias RunningCheck = (_ appURL: URL) -> Bool

  private struct PendingRequest {
    let fileURL: URL
    let appURL: URL?
    let completion: (Bool) -> Void
  }

  private let lock = NSLock()
  private let queue = DispatchQueue(label: "com.driveglass.player_open", qos: .userInitiated)
  private let coalesceDelay: TimeInterval
  private let warmSettleDelay: TimeInterval
  private let coldLaunchSettleDelay: TimeInterval
  private let openTimeout: TimeInterval
  private let hardCap: TimeInterval
  private let isApplicationRunning: RunningCheck
  private let openHandler: OpenHandler

  private final class BatchState: @unchecked Sendable {
    let id: UInt64
    let batch: [PendingRequest]
    let wasRunning: Bool
    private let lock = NSLock()
    private var finished = false
    private var timedOut = false
    private var completed = false

    init(id: UInt64, batch: [PendingRequest], wasRunning: Bool) {
      self.id = id
      self.batch = batch
      self.wasRunning = wasRunning
    }

    func complete(success: Bool) {
      lock.lock()
      let already = completed
      completed = true
      lock.unlock()
      if already { return }
      PlayerOpenCoordinator.deliver(batch, success: success)
    }

    func markFinished() -> Bool? {
      lock.lock()
      defer { lock.unlock() }
      guard !finished else { return nil }
      finished = true
      return timedOut
    }

    func markTimedOutAndShouldArmHard() -> Bool {
      lock.lock()
      defer { lock.unlock() }
      timedOut = true
      return !finished
    }
  }

  private var pending: [PendingRequest] = []
  private var isProcessing = false
  private var coalesceScheduled = false
  private var isDisposed = false
  private var activeBatchID: UInt64 = 0
  private var activeBatchState: BatchState?
  private var activeTimeoutWorkItem: DispatchWorkItem?

  init(
    coalesceDelay: TimeInterval = 0.04,
    warmSettleDelay: TimeInterval = 0.15,
    coldLaunchSettleDelay: TimeInterval = 0.6,
    openTimeout: TimeInterval = 10.0,
    hardCap: TimeInterval? = nil,
    isApplicationRunning: @escaping RunningCheck = PlayerOpenCoordinator.defaultIsApplicationRunning,
    openHandler: @escaping OpenHandler = PlayerOpenCoordinator.defaultOpen
  ) {
    self.coalesceDelay = max(0, coalesceDelay)
    self.warmSettleDelay = max(0, warmSettleDelay)
    self.coldLaunchSettleDelay = max(0, coldLaunchSettleDelay)
    self.openTimeout = max(0.05, openTimeout)
    self.hardCap = hardCap ?? self.openTimeout * 5
    self.isApplicationRunning = isApplicationRunning
    self.openHandler = openHandler
  }

  func enqueue(
    fileURL: URL,
    appURL: URL?,
    completion: @escaping (Bool) -> Void
  ) {
    lock.lock()
    if isDisposed {
      lock.unlock()
      DispatchQueue.main.async { completion(false) }
      return
    }
    pending.append(PendingRequest(fileURL: fileURL, appURL: appURL, completion: completion))
    let shouldSchedule = !isProcessing && !coalesceScheduled
    if shouldSchedule {
      coalesceScheduled = true
    }
    lock.unlock()

    guard shouldSchedule else { return }
    if coalesceDelay > 0 {
      queue.asyncAfter(deadline: .now() + coalesceDelay) { [weak self] in
        self?.drainNextBatch()
      }
    } else {
      queue.async { [weak self] in
        self?.drainNextBatch()
      }
    }
  }

  func dispose() {
    lock.lock()
    guard !isDisposed else {
      lock.unlock()
      return
    }
    isDisposed = true
    let remaining = pending
    pending.removeAll()
    let activeTimeout = activeTimeoutWorkItem
    activeTimeoutWorkItem = nil
    let activeBatch = activeBatchState
    activeBatchState = nil
    lock.unlock()

    activeTimeout?.cancel()
    activeBatch?.complete(success: false)

    guard !remaining.isEmpty else { return }
    DispatchQueue.main.async {
      for request in remaining {
        request.completion(false)
      }
    }
  }

  private func finishBatch(_ state: BatchState, success: Bool) {
    guard let late = state.markFinished() else { return }

    lock.lock()
    var timer: DispatchWorkItem?
    if activeBatchID == state.id {
      timer = activeTimeoutWorkItem
      activeTimeoutWorkItem = nil
      activeBatchState = nil
    }
    lock.unlock()
    timer?.cancel()

    state.complete(success: success)

    let settleDelay = (!success || (state.wasRunning && !late)) ? warmSettleDelay : coldLaunchSettleDelay
    scheduleFinishProcessing(after: settleDelay)
  }

  private func drainNextBatch() {
    lock.lock()
    coalesceScheduled = false
    if isDisposed {
      let remaining = pending
      pending.removeAll()
      lock.unlock()
      if !remaining.isEmpty {
        DispatchQueue.main.async {
          for request in remaining {
            request.completion(false)
          }
        }
      }
      return
    }
    guard !isProcessing, !pending.isEmpty else {
      lock.unlock()
      return
    }
    isProcessing = true
    activeBatchID &+= 1
    let batchID = activeBatchID

    let targetAppKey = pending[0].appURL?.standardizedFileURL
    var splitIndex = 1
    while splitIndex < pending.count,
          pending[splitIndex].appURL?.standardizedFileURL == targetAppKey {
      splitIndex += 1
    }
    let batch = Array(pending[..<splitIndex])
    pending.removeFirst(splitIndex)
    lock.unlock()

    var seenPaths = Set<String>()
    var uniqueURLs: [URL] = []
    uniqueURLs.reserveCapacity(batch.count)
    for request in batch {
      let standardizedPath = request.fileURL.standardizedFileURL.path
      if seenPaths.insert(standardizedPath).inserted {
        uniqueURLs.append(request.fileURL)
      }
    }

    // Resolve the target app, bundle identifier, and running state off main
    // before hopping to DispatchQueue.main to invoke NSWorkspace.shared.open.
    let finalUniqueURLs = uniqueURLs
    let rawAppURL = batch[0].appURL
    let resolvedAppURL = rawAppURL ?? finalUniqueURLs.first.flatMap {
      NSWorkspace.shared.urlForApplication(toOpen: $0)
    }
    let wasRunning = resolvedAppURL.map { self.isApplicationRunning($0) } ?? true
    let state = BatchState(id: batchID, batch: batch, wasRunning: wasRunning)

    DispatchQueue.main.async { [weak self] in
      guard let self = self else {
        state.complete(success: false)
        return
      }
      let disposedNow: Bool = {
        self.lock.lock()
        defer { self.lock.unlock() }
        return self.isDisposed || self.activeBatchID != state.id
      }()
      guard !disposedNow else {
        state.complete(success: false)
        return
      }

      let timer = DispatchWorkItem { [weak self] in
        guard let self = self else {
          state.complete(success: false)
          return
        }
        NSLog(
          "Glass Drive: openInPlayer timed out after %.1fs for %@",
          self.openTimeout,
          resolvedAppURL?.path ?? "default handler"
        )
        let armHard = state.markTimedOutAndShouldArmHard()
        state.complete(success: false)
        // An infinite cap is never armed: only the open's own completion releases.
        guard armHard, self.hardCap.isFinite else { return }

        // Hard cap (~AppleEvent timeout) so a handler that never returns cannot wedge the queue.
        let hard = DispatchWorkItem { [weak self] in
          self?.finishBatch(state, success: false)
        }
        let shouldScheduleHard: Bool = {
          self.lock.lock()
          defer { self.lock.unlock() }
          guard !self.isDisposed, self.activeBatchID == state.id else {
            return false
          }
          self.activeTimeoutWorkItem = hard
          return true
        }()
        if shouldScheduleHard {
          self.queue.asyncAfter(deadline: .now() + self.hardCap, execute: hard)
        }
      }

      let shouldArmTimer: Bool = {
        self.lock.lock()
        defer { self.lock.unlock() }
        guard !self.isDisposed, self.activeBatchID == state.id else {
          return false
        }
        self.activeBatchState = state
        self.activeTimeoutWorkItem = timer
        return true
      }()
      guard shouldArmTimer else {
        state.complete(success: false)
        return
      }
      self.queue.asyncAfter(deadline: .now() + self.openTimeout, execute: timer)

      self.openHandler(finalUniqueURLs, resolvedAppURL) { [weak self] success in
        guard let self = self else {
          state.complete(success: success)
          return
        }
        self.finishBatch(state, success: success)
      }
    }
  }

  private static func deliver(_ batch: [PendingRequest], success: Bool) {
    DispatchQueue.main.async {
      for request in batch {
        request.completion(success)
      }
    }
  }

  private func scheduleFinishProcessing(after settleDelay: TimeInterval) {
    let finishProcessing = { [weak self] in
      guard let self = self else { return }
      self.lock.lock()
      self.isProcessing = false
      let hasMore = !self.pending.isEmpty && !self.isDisposed
      self.lock.unlock()
      if hasMore {
        self.drainNextBatch()
      }
    }
    if settleDelay > 0 {
      queue.asyncAfter(deadline: .now() + settleDelay, execute: finishProcessing)
    } else {
      queue.async(execute: finishProcessing)
    }
  }

  private static func defaultIsApplicationRunning(at appURL: URL) -> Bool {
    let targetPath = appURL.standardizedFileURL.path
    if let bundleId = Bundle(url: appURL)?.bundleIdentifier,
       !NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).isEmpty {
      return true
    }
    return NSWorkspace.shared.runningApplications.contains { app in
      app.bundleURL?.standardizedFileURL.path == targetPath
    }
  }

  private static func defaultOpen(
    urls: [URL],
    appURL: URL?,
    completion: @escaping (Bool) -> Void
  ) {
    guard let firstURL = urls.first else {
      completion(false)
      return
    }
    let config = NSWorkspace.OpenConfiguration()
    config.activates = true
    if let resolvedAppURL = appURL {
      NSWorkspace.shared.open(urls, withApplicationAt: resolvedAppURL, configuration: config) { app, error in
        completion(error == nil && app != nil)
      }
    } else {
      NSWorkspace.shared.open(firstURL, configuration: config) { app, error in
        completion(error == nil && app != nil)
      }
    }
  }
}

final class HostBridgePlugin: NSObject {
  static let methodChannelName = "drive_glass/host_bridge"
  static let accentEventChannelName = "drive_glass/accent_color"
  static let accentP3EventChannelName = "drive_glass/accent_color_p3"
  static let windowActiveEventChannelName = "drive_glass/window_active"
  static let accessibilityEventChannelName = "drive_glass/accessibility"
  static let windowStateEventChannelName = "drive_glass/window_state"
  static let glassViewType = "drive_glass/glass_surface"

  private weak var window: NSWindow?
  private let methodChannel: FlutterMethodChannel
  private let accentEventChannel: FlutterEventChannel
  private let accentP3EventChannel: FlutterEventChannel
  private let windowActiveEventChannel: FlutterEventChannel
  private let accessibilityEventChannel: FlutterEventChannel
  private final class FlutterResultBox: @unchecked Sendable {
    // Always invoked on DispatchQueue.main.
    let call: FlutterResult
    init(_ call: @escaping FlutterResult) { self.call = call }
  }

  private let accessibilityStreamHandler: AccessibilityDisplayStreamHandler
  private let windowStateEventChannel: FlutterEventChannel
  private let windowStateStreamHandler: WindowStateStreamHandler
  private let accentStreamHandler: AccentColorStreamHandler
  private let accentP3StreamHandler: AccentColorStreamHandler
  private let windowActiveStreamHandler: WindowActiveStreamHandler
  let quickLookController = QuickLookPreviewController()
  static func makeLane(_ name: String, width: Int) -> OperationQueue {
    let queue = OperationQueue()
    queue.name = name
    queue.qualityOfService = .userInitiated
    queue.maxConcurrentOperationCount = width
    return queue
  }
  let thumbnailQueue = ThumbnailVideoLanes(name: "com.driveglass.thumbnail_quality")
  let frameExtractQueue = ThumbnailVideoLanes(name: "com.driveglass.thumbnail_extract")
  let scoreQueue = makeLane("com.driveglass.thumbnail_score", width: 2)
  let playerOpenCoordinator = PlayerOpenCoordinator()
  private let stateLock = NSLock()
  nonisolated(unsafe) private var backgroundActivity: NSObjectProtocol?
  nonisolated(unsafe) private var isDisposed = false

  @MainActor
  init(registrar: any FlutterPluginRegistrar, window: NSWindow) {
    self.window = window
    self.methodChannel = FlutterMethodChannel(
      name: Self.methodChannelName,
      binaryMessenger: registrar.messenger
    )
    self.accentEventChannel = FlutterEventChannel(
      name: Self.accentEventChannelName,
      binaryMessenger: registrar.messenger
    )
    self.accentP3EventChannel = FlutterEventChannel(
      name: Self.accentP3EventChannelName,
      binaryMessenger: registrar.messenger
    )
    self.windowActiveEventChannel = FlutterEventChannel(
      name: Self.windowActiveEventChannelName,
      binaryMessenger: registrar.messenger
    )
    self.accessibilityEventChannel = FlutterEventChannel(
      name: Self.accessibilityEventChannelName,
      binaryMessenger: registrar.messenger
    )
    self.windowStateEventChannel = FlutterEventChannel(
      name: Self.windowStateEventChannelName,
      binaryMessenger: registrar.messenger
    )
    self.accessibilityStreamHandler = AccessibilityDisplayStreamHandler()
    self.accentStreamHandler = AccentColorStreamHandler(useDisplayP3: false)
    self.accentP3StreamHandler = AccentColorStreamHandler(useDisplayP3: true)
    self.windowActiveStreamHandler = WindowActiveStreamHandler(window: window)
    self.windowStateStreamHandler = WindowStateStreamHandler(window: window)
    super.init()

    registrar.register(DriveGlassSurfaceFactory(), withId: Self.glassViewType)
    accentEventChannel.setStreamHandler(accentStreamHandler)
    accentP3EventChannel.setStreamHandler(accentP3StreamHandler)
    windowActiveEventChannel.setStreamHandler(windowActiveStreamHandler)
    accessibilityEventChannel.setStreamHandler(accessibilityStreamHandler)
    windowStateEventChannel.setStreamHandler(windowStateStreamHandler)
    methodChannel.setMethodCallHandler { [weak self] call, result in
      MainActor.assumeIsolated {
        self?.handle(call, result: result)
      }
    }
  }

  deinit {
    cancelWorkAndObservers()
  }

  nonisolated private func isPluginDisposed() -> Bool {
    stateLock.lock()
    defer { stateLock.unlock() }
    return isDisposed
  }

  nonisolated private func endBackgroundWorkActivity() {
    stateLock.lock()
    let activity = backgroundActivity
    backgroundActivity = nil
    stateLock.unlock()
    if let activity {
      ProcessInfo.processInfo.endActivity(activity)
    }
  }

  nonisolated func cancelWorkAndObservers() {
    endBackgroundWorkActivity()
    thumbnailQueue.cancelAllOperations()
    frameExtractQueue.cancelAllOperations()
    scoreQueue.cancelAllOperations()
    playerOpenCoordinator.dispose()
    accentStreamHandler.removeObserver()
    accentP3StreamHandler.removeObserver()
    windowActiveStreamHandler.removeObservers()
    accessibilityStreamHandler.removeObserver()
    windowStateStreamHandler.removeObservers()
  }

  @MainActor
  func dispose() {
    stateLock.lock()
    guard !isDisposed else {
      stateLock.unlock()
      return
    }
    isDisposed = true
    stateLock.unlock()
    cancelWorkAndObservers()
    methodChannel.setMethodCallHandler(nil)
    accentEventChannel.setStreamHandler(nil)
    accentP3EventChannel.setStreamHandler(nil)
    windowActiveEventChannel.setStreamHandler(nil)
    accessibilityEventChannel.setStreamHandler(nil)
    windowStateEventChannel.setStreamHandler(nil)
    accentStreamHandler.dispose()
    accentP3StreamHandler.dispose()
    windowActiveStreamHandler.dispose()
    accessibilityStreamHandler.dispose()
    windowStateStreamHandler.dispose()
    quickLookController.updatePreviewURLs([], initialIndex: 0)
    if QLPreviewPanel.sharedPreviewPanelExists(),
       let panel = QLPreviewPanel.shared() {
      panel.dataSource = nil
      panel.delegate = nil
    }
  }

  @MainActor
  private func updateBackgroundWorkActivity(active: Bool) {
    if active {
      stateLock.lock()
      let shouldBegin = !isDisposed && backgroundActivity == nil
      stateLock.unlock()
      guard shouldBegin else { return }
      let activity = ProcessInfo.processInfo.beginActivity(
        options: .userInitiatedAllowingIdleSystemSleep,
        reason: "Processing queued Glass Drive tasks and thumbnails"
      )
      var staleActivity: NSObjectProtocol?
      stateLock.lock()
      if isDisposed || backgroundActivity != nil {
        staleActivity = activity
      } else {
        backgroundActivity = activity
      }
      stateLock.unlock()
      if let staleActivity {
        ProcessInfo.processInfo.endActivity(staleActivity)
      }
    } else {
      endBackgroundWorkActivity()
    }
  }

  @MainActor
  static func currentAccentColorArgb() -> Int {
    var resolved: NSColor?
    let appearance = NSApp?.effectiveAppearance ?? NSAppearance.currentDrawing()
    appearance.performAsCurrentDrawingAppearance {
      resolved = NSColor.controlAccentColor.usingColorSpace(.sRGB)
        ?? NSColor.controlAccentColor.usingColorSpace(.deviceRGB)
    }
    guard let color = resolved else {
      return 0xFF007AFF
    }
    let a = Int((color.alphaComponent * 255.0).rounded()) & 0xFF
    let r = Int((color.redComponent * 255.0).rounded()) & 0xFF
    let g = Int((color.greenComponent * 255.0).rounded()) & 0xFF
    let b = Int((color.blueComponent * 255.0).rounded()) & 0xFF
    return (a << 24) | (r << 16) | (g << 8) | b
  }

  @MainActor
  static func currentAccentColorP3() -> [String: Any] {
    var p3Color: NSColor?
    var fallbackColor: NSColor?
    let appearance = NSApp?.effectiveAppearance ?? NSAppearance.currentDrawing()
    appearance.performAsCurrentDrawingAppearance {
      p3Color = NSColor.controlAccentColor.usingColorSpace(.displayP3)
      if p3Color == nil {
        fallbackColor = NSColor.controlAccentColor.usingColorSpace(.sRGB)
          ?? NSColor.controlAccentColor.usingColorSpace(.deviceRGB)
      }
    }
    if let color = p3Color {
      return [
        "r": Double(color.redComponent),
        "g": Double(color.greenComponent),
        "b": Double(color.blueComponent),
        "a": Double(color.alphaComponent),
        "isDisplayP3": true,
      ]
    }
    if let color = fallbackColor {
      return [
        "r": Double(color.redComponent),
        "g": Double(color.greenComponent),
        "b": Double(color.blueComponent),
        "a": Double(color.alphaComponent),
        "isDisplayP3": false,
      ]
    }
    return [
      "r": 0.0,
      "g": 0.4784313725,
      "b": 1.0,
      "a": 1.0,
      "isDisplayP3": false,
    ]
  }

  @MainActor
  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "getAccentColorArgb":
      result(Self.currentAccentColorArgb())

    case "getAccentColorP3":
      result(Self.currentAccentColorP3())

    case "supportsLiquidGlass":
      if #available(macOS 26.0, *) {
        result(true)
      } else {
        result(false)
      }

    case "showQuickLook":
      guard let args = call.arguments as? [String: Any] else {
        result(FlutterError(code: "INVALID_ARGS", message: "Missing arguments", details: nil))
        return
      }
      var rawPaths: [String] = []
      if let filePaths = args["filePaths"] as? [String], !filePaths.isEmpty {
        rawPaths = filePaths
      } else if let filePath = args["filePath"] as? String, !filePath.isEmpty {
        rawPaths = [filePath]
      }
      guard !rawPaths.isEmpty else {
        result(FlutterError(code: "INVALID_ARGS", message: "Missing filePath", details: nil))
        return
      }
      let initialIndex = (args["initialIndex"] as? NSNumber)?.intValue ?? 0
      presentQuickLook(filePaths: rawPaths, initialIndex: initialIndex, result: result)

    case "getOpenWithApps":
      guard
        let args = call.arguments as? [String: Any],
        let filePath = args["filePath"] as? String,
        !filePath.isEmpty
      else {
        result([[String: Any]]())
        return
      }
      DispatchQueue.global(qos: .userInitiated).async {
        let apps = Self.openWithApps(forFileAtPath: filePath)
        DispatchQueue.main.async {
          result(apps)
        }
      }

    case "getOpenWithAppsForExtension":
      guard
        let args = call.arguments as? [String: Any],
        let rawExt = args["extension"] as? String,
        !rawExt.isEmpty
      else {
        result([[String: Any]]())
        return
      }
      DispatchQueue.global(qos: .userInitiated).async {
        let apps = Self.openWithApps(forExtension: rawExt)
        DispatchQueue.main.async {
          result(apps)
        }
      }

    case "openWithApp":
      guard
        let args = call.arguments as? [String: Any],
        let filePath = args["filePath"] as? String,
        let appPath = args["appPath"] as? String,
        !filePath.isEmpty,
        !appPath.isEmpty
      else {
        result(false)
        return
      }
      let alreadyVerified = (args["alreadyVerified"] as? Bool) ?? false
      openFile(
        atPath: filePath,
        withAppAtPath: appPath,
        alreadyVerified: alreadyVerified,
        result: result
      )

    case "showContextMenu":
      let args = call.arguments as? [String: Any] ?? [:]
      let x = (args["x"] as? NSNumber)?.doubleValue ?? 0.0
      let y = (args["y"] as? NSNumber)?.doubleValue ?? 0.0
      let items = args["items"] as? [[String: Any]] ?? []
      let openWithApps = args["openWithApps"] as? [[String: Any]] ?? []
      presentContextMenu(x: x, y: y, items: items, openWithApps: openWithApps, result: result)

    case "startFileDrag":
      let args = call.arguments as? [String: Any] ?? [:]
      let filePaths = args["filePaths"] as? [String] ?? []
      beginFileDrag(filePaths: filePaths, result: result)

    case "copyFilesToPasteboard":
      let args = call.arguments as? [String: Any] ?? [:]
      let filePaths = args["filePaths"] as? [String] ?? []
      // Stat off the main thread: a stalled NFS mount would hang the app.
      let changeCount = NSPasteboard.general.changeCount
      DispatchQueue.global(qos: .userInitiated).async {
        let existing = Self.filterExistingPaths(filePaths)
        DispatchQueue.main.async {
          // A newer copy (ours or another app's) landed while this one waited.
          guard NSPasteboard.general.changeCount == changeCount else {
            result(false)
            return
          }
          result(Self.writeURLs(existing, to: .general))
        }
      }

    case "readFilesFromPasteboard":
      DispatchQueue.main.async {
        result(Self.readFiles(from: .general))
      }

    case "pickDownloadDirectory":
      let args = call.arguments as? [String: Any]
      let initialDirectory = args?["initialDirectory"] as? String
      presentOpenPanelForDirectory(initialDirectory: initialDirectory, result: result)

    case "sendUserNotification":
      guard
        let args = call.arguments as? [String: Any],
        let title = args["title"] as? String,
        let body = args["body"] as? String
      else {
        result(nil)
        return
      }
      let identifier = args["identifier"] as? String
      deliverUserNotification(
        title: title,
        body: body,
        identifier: identifier,
        result: result
      )

    case "openInPlayer":
      guard
        let args = call.arguments as? [String: Any],
        let filePath = args["filePath"] as? String,
        !filePath.isEmpty
      else {
        result(false)
        return
      }
      let playerAppPath = args["playerAppPath"] as? String
      let alreadyVerified = (args["alreadyVerified"] as? Bool) ?? false
      openInPlayer(
        filePath: filePath,
        playerAppPath: playerAppPath,
        alreadyVerified: alreadyVerified,
        result: result
      )

    case "openTerminalWithCommand":
      guard
        let args = call.arguments as? [String: Any],
        let command = args["command"] as? String,
        !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      else {
        result(false)
        return
      }
      openTerminalWithCommand(command, result: result)

    case "revealInFinder":
      guard
        let args = call.arguments as? [String: Any],
        let filePath = args["filePath"] as? String,
        !filePath.isEmpty
      else {
        result(false)
        return
      }
      // Stat off main: a stalled mount must not hang the window.
      DispatchQueue.global(qos: .userInitiated).async {
        let exists = FileManager.default.fileExists(atPath: filePath)
        DispatchQueue.main.async {
          if exists {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: filePath)])
            // Selecting alone can leave the Finder window behind this app's:
            // hand activation over explicitly.
            if let finder = NSRunningApplication
              .runningApplications(withBundleIdentifier: "com.apple.finder").first {
              if #available(macOS 14.0, *) {
                NSApp.yieldActivation(to: finder)
              }
              finder.activate()
            }
          }
          result(exists)
        }
      }

    case "moveToTrash":
      guard
        let args = call.arguments as? [String: Any],
        let path = args["path"] as? String,
        !path.isEmpty
      else {
        result(false)
        return
      }
      // Off main: trashing a large folder or a cloud item can take a while.
      DispatchQueue.global(qos: .utility).async {
        var trashed = false
        do {
          try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil)
          trashed = true
        } catch {
          NSLog("Glass Drive: moveToTrash failed for %@: %@", path, error.localizedDescription)
        }
        DispatchQueue.main.async { result(trashed) }
      }

    case "openUrl":
      guard
        let args = call.arguments as? [String: Any],
        let rawUrl = args["url"] as? String,
        let url = URL(string: rawUrl),
        let scheme = url.scheme?.lowercased(),
        scheme == "https" || scheme == "http"
      else {
        result(false)
        return
      }
      result(NSWorkspace.shared.open(url))

    case "chooseUploadItems":
      DispatchQueue.main.async { [weak self] in
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Upload"
        let done: (NSApplication.ModalResponse) -> Void = { response in
          result(response == .OK ? panel.urls.map { $0.path } : [String]())
        }
        // The main window, not keyWindow: the key window can be the Quick Look panel.
        if let window = self?.window {
          panel.beginSheetModal(for: window, completionHandler: done)
        } else {
          panel.begin(completionHandler: done)
        }
      }

    case "chooseImage":
      DispatchQueue.main.async { [weak self] in
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.jpeg, .png, .heic]
        panel.prompt = "Choose"
        let done: (NSApplication.ModalResponse) -> Void = { response in
          guard response == .OK, let url = panel.url else {
            result(nil)
            return
          }
          self?.resolvePickedThumbnailImage(at: url, result: result)
        }
        if let window = self?.window {
          panel.beginSheetModal(for: window, completionHandler: done)
        } else {
          panel.begin(completionHandler: done)
        }
      }

    case "setWindowTitle":
      let args = call.arguments as? [String: Any]
      let title = args?["title"] as? String ?? "Glass Drive"
      DispatchQueue.main.async { [weak self] in
        self?.window?.title = title
        result(nil)
      }

    case "setBackgroundWorkActive":
      let args = call.arguments as? [String: Any]
      let active = (args?["active"] as? Bool) ?? false
      updateBackgroundWorkActivity(active: active)
      result(nil)

    case "setWindowMovable":
      window?.isMovable = call.arguments as? Bool ?? true
      result(nil)

    case "performWindowDrag":
      DispatchQueue.main.async { [weak self] in
        guard let window = self?.window else {
          result(nil)
          return
        }
        let current = NSApp.currentEvent
        let dragEvent: NSEvent?
        if let e = current, e.type == .leftMouseDown || e.type == .leftMouseDragged {
          dragEvent = e
        } else if let tracked = (window as? MainFlutterWindow)?.lastLeftMouseEvent,
                  tracked.type == .leftMouseDown || tracked.type == .leftMouseDragged {
          dragEvent = tracked
        } else {
          dragEvent = nil
        }
        if let event = dragEvent {
          window.performDrag(with: event)
          (window as? MainFlutterWindow)?.resyncFlutterMouseButtons()
        }
        result(nil)
      }

    case "scoreThumbnail":
      guard
        let args = call.arguments as? [String: Any],
        let path = args["path"] as? String,
        !path.isEmpty
      else {
        result(FlutterError(code: "INVALID_ARGS", message: "Missing path", details: nil))
        return
      }
      let resultBox = FlutterResultBox(result)
      let score: @Sendable () -> Void = { [scoreQueue] in
        scoreQueue.addOperation {
          let scored = ThumbnailQuality.scoreThumbnail(atPath: path).toDictionary()
          DispatchQueue.main.async {
            resultBox.call(scored)
          }
        }
      }
      // A background scan stores its score for good, so it waits for the
      // intro check, outside the queue that user requests share.
      if args["waitForTextModel"] as? Bool ?? false {
        ThumbnailQuality.loadTextModel(then: score)
      } else {
        score()
      }

    case "sampleVideoFrames":
      guard
        let args = call.arguments as? [String: Any],
        let videoPath = args["videoPath"] as? String,
        let destPath = args["destPath"] as? String,
        !videoPath.isEmpty,
        !destPath.isEmpty
      else {
        result(FlutterError(code: "INVALID_ARGS", message: "Missing videoPath or destPath", details: nil))
        return
      }
      let positions = (args["positions"] as? [NSNumber])?.map(\.doubleValue)
        ?? ThumbnailQuality.defaultSamplePositions
      let resultBox = FlutterResultBox(result)
      thumbnailQueue.addOperation(
        videoPath: videoPath, mountBacked: args["mountBacked"] as? Bool ?? false
      ) {
        let sampled = ThumbnailQuality.sampleVideoFrames(
          videoPath: videoPath,
          positions: positions,
          destPath: destPath
        ).toDictionary()
        DispatchQueue.main.async {
          resultBox.call(sampled)
        }
      }

    case "extractFrameAt":
      guard
        let args = call.arguments as? [String: Any],
        let videoPath = args["videoPath"] as? String,
        let destPath = args["destPath"] as? String,
        !videoPath.isEmpty,
        !destPath.isEmpty
      else {
        result(FlutterError(code: "INVALID_ARGS", message: "Missing videoPath or destPath", details: nil))
        return
      }
      let timestampMs = (args["timestampMs"] as? NSNumber)?.intValue ?? 0
      let resultBox = FlutterResultBox(result)
      frameExtractQueue.addOperation(
        videoPath: videoPath, mountBacked: args["mountBacked"] as? Bool ?? false
      ) {
        let extracted = ThumbnailQuality.extractFrameAt(
          videoPath: videoPath,
          timestampMs: timestampMs,
          destPath: destPath
        ).toDictionary()
        DispatchQueue.main.async {
          resultBox.call(extracted)
        }
      }

    case "arrangeWindow":
      let raw = (call.arguments as? [String: Any])?["arrangement"] as? String
      guard let raw, let arrangement = WindowArrangement(rawValue: raw) else {
        result(FlutterError(code: "INVALID_ARGS", message: "Unknown window arrangement", details: raw))
        return
      }
      DispatchQueue.main.async { [weak self] in
        (self?.window as? MainFlutterWindow)?.arrange(arrangement)
        result(nil)
      }

    case "zoomWindow":
      DispatchQueue.main.async { [weak self] in
        (self?.window as? MainFlutterWindow)?.zoomWindow()
        result(nil)
      }

    case "restoreWindowSize":
      DispatchQueue.main.async { [weak self] in
        (self?.window as? MainFlutterWindow)?.restoreWindowSize()
        result(nil)
      }

    case "toggleWindowFullScreen":
      DispatchQueue.main.async { [weak self] in
        (self?.window as? MainFlutterWindow)?.toggleWindowFullScreen()
        result(nil)
      }

    case "performTitlebarDoubleClick":
      DispatchQueue.main.async { [weak self] in
        (self?.window as? MainFlutterWindow)?.performTitlebarDoubleClick()
        result(nil)
      }

    case "closeWindow":
      DispatchQueue.main.async { [weak self] in
        guard let window = self?.window else {
          result(nil)
          return
        }
        window.performClose(nil)
        result(nil)
      }

    case "atomicWriteBytes":
      guard
        let args = call.arguments as? [String: Any],
        let destinationPath = args["destinationPath"] as? String,
        let typedData = args["bytes"] as? FlutterStandardTypedData,
        !destinationPath.isEmpty
      else {
        result(false)
        return
      }
      let trashExisting = (args["trashExisting"] as? Bool) ?? false
      let data = typedData.data
      DispatchQueue.global(qos: .userInitiated).async {
        let ok = Self.atomicWriteBytes(data, to: destinationPath, trashExisting: trashExisting)
        DispatchQueue.main.async { result(ok) }
      }

    case "recoverableReplace":
      guard
        let args = call.arguments as? [String: Any],
        let sourcePath = args["sourcePath"] as? String,
        let destinationPath = args["destinationPath"] as? String,
        !sourcePath.isEmpty,
        !destinationPath.isEmpty
      else {
        result(ReplaceOutcome.failed.rawValue)
        return
      }
      let moveSource = (args["moveSource"] as? Bool) ?? false
      DispatchQueue.global(qos: .userInitiated).async {
        let outcome = Self.recoverableReplace(
          sourcePath: sourcePath,
          destinationPath: destinationPath,
          moveSource: moveSource
        )
        DispatchQueue.main.async { result(outcome.rawValue) }
      }

    case "inspectPathCapabilities":
      guard
        let args = call.arguments as? [String: Any],
        let destinationPath = args["destinationPath"] as? String,
        !destinationPath.isEmpty
      else {
        result([
          "exists": false,
          "isWritable": false,
          "isCaseSensitiveVolume": false,
          "hasCaseOnlyCollision": false,
        ])
        return
      }
      DispatchQueue.global(qos: .userInitiated).async {
        let info = Self.inspectPathCapabilities(atPath: destinationPath)
        DispatchQueue.main.async { result(info) }
      }

    default:
      result(FlutterMethodNotImplemented)
    }
  }

  /// Files dragged over the window, 0 once they left or were dropped.
  func notifyFilesHovering(_ count: Int) {
    guard !isPluginDisposed() else { return }
    DispatchQueue.main.async { [weak self] in
      guard let self = self, !self.isPluginDisposed() else { return }
      self.methodChannel.invokeMethod("onFilesHovering", arguments: count)
    }
  }

  func notifyFilesDropped(_ filePaths: [String], operation: String = "copy") {
    guard !isPluginDisposed(), !filePaths.isEmpty else { return }
    DispatchQueue.main.async { [weak self] in
      guard let self = self, !self.isPluginDisposed() else { return }
      self.methodChannel.invokeMethod(
        "onFilesDropped",
        arguments: [
          "filePaths": filePaths,
          "operation": operation,
        ]
      )
    }
  }

  // MARK: - Safety Rails & Filesystem Helpers

  /// `fsync` alone leaves data in the drive's own cache on macOS. Volumes
  /// without F_FULLFSYNC fall back to it.
  static func flushToDisk(_ fd: Int32) -> Int32 {
    Darwin.fcntl(fd, F_FULLFSYNC) == 0 ? 0 : Darwin.fsync(fd)
  }

  /// Makes a rename or removal inside [url] survive a power loss.
  private static func syncDirectory(_ url: URL, sync: (Int32) -> Int32 = flushToDisk) -> Bool {
    let fd = Darwin.open(url.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    guard fd >= 0 else {
      NSLog("Glass Drive: directory open failed for %@: errno %d", url.path, errno)
      return false
    }
    defer { Darwin.close(fd) }
    guard sync(fd) == 0 else {
      NSLog("Glass Drive: directory flush failed for %@: errno %d", url.path, errno)
      return false
    }
    return true
  }

  /// True when both paths lead to one file: through `..`, a link or letter case.
  private static func isSameFile(_ a: String, _ b: String) -> Bool {
    var x = stat()
    var y = stat()
    return stat(a, &x) == 0 && stat(b, &y) == 0 && x.st_dev == y.st_dev && x.st_ino == y.st_ino
  }

  static func atomicWriteBytes(
    _ data: Data,
    to destinationPath: String,
    trashExisting: Bool
  ) -> Bool {
    let fm = FileManager.default
    let destURL = URL(fileURLWithPath: destinationPath)
    let parentURL = destURL.deletingLastPathComponent()
    var isDir: ObjCBool = false
    guard fm.fileExists(atPath: parentURL.path, isDirectory: &isDir), isDir.boolValue else {
      return false
    }

    let tempURL = parentURL.appendingPathComponent(
      ".\(destURL.lastPathComponent).tmp.\(UUID().uuidString)"
    )
    let fd = Darwin.open(tempURL.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, mode_t(0o644))
    guard fd >= 0 else { return false }

    var wroteAll = false
    defer {
      if !wroteAll {
        do {
          try fm.removeItem(at: tempURL)
        } catch {
          NSLog("Glass Drive: atomicWriteBytes cleanup failed for %@: %@", tempURL.path, error.localizedDescription)
        }
      }
    }

    let writeSucceeded = data.withUnsafeBytes { rawBuffer -> Bool in
      guard let baseAddress = rawBuffer.baseAddress else { return true }
      var remaining = rawBuffer.count
      var offset = 0
      while remaining > 0 {
        let written = Darwin.write(fd, baseAddress.advanced(by: offset), remaining)
        if written < 0 {
          if errno == EINTR { continue }
          return false
        }
        remaining -= written
        offset += written
      }
      return true
    }

    let syncSucceeded = writeSucceeded && (flushToDisk(fd) == 0)
    let closeSucceeded = Darwin.close(fd) == 0
    guard writeSucceeded && syncSucceeded && closeSucceeded else {
      return false
    }

    if trashExisting && fm.fileExists(atPath: destinationPath) {
      do {
        try fm.trashItem(at: destURL, resultingItemURL: nil)
      } catch {
        NSLog("Glass Drive: atomicWriteBytes trashItem failed for %@: %@", destinationPath, error.localizedDescription)
        return false
      }
    }

    guard Darwin.rename(tempURL.path, destURL.path) == 0 else {
      return false
    }
    wroteAll = true
    // The new bytes are in place either way; a failed flush is only logged.
    _ = syncDirectory(parentURL)
    return true
  }

  /// Sent to Dart by name.
  enum ReplaceOutcome: String {
    /// The destination does not hold the new content. What it held is still
    /// there, or in the Trash if the final rename failed.
    case failed
    case replaced
    /// The destination holds the new content, but the source of a move could
    /// not be removed, or was kept because the rename could not be flushed.
    case replacedSourceKept
  }

  static func recoverableReplace(
    sourcePath: String,
    destinationPath: String,
    moveSource: Bool,
    sync: (Int32) -> Int32 = flushToDisk
  ) -> ReplaceOutcome {
    let fm = FileManager.default
    guard fm.fileExists(atPath: sourcePath), !isSameFile(sourcePath, destinationPath) else {
      return .failed
    }
    let sourceURL = URL(fileURLWithPath: sourcePath)
    let destURL = URL(fileURLWithPath: destinationPath)
    let parentURL = destURL.deletingLastPathComponent()
    var isDir: ObjCBool = false
    guard fm.fileExists(atPath: parentURL.path, isDirectory: &isDir), isDir.boolValue else {
      return .failed
    }

    let tempURL = parentURL.appendingPathComponent(
      ".\(destURL.lastPathComponent).tmp.\(UUID().uuidString)"
    )
    var committed = false
    defer {
      if !committed && fm.fileExists(atPath: tempURL.path) {
        do {
          try fm.removeItem(at: tempURL)
        } catch {
          NSLog("Glass Drive: recoverableReplace cleanup failed for %@: %@", tempURL.path, error.localizedDescription)
        }
      }
    }

    do {
      try fm.copyItem(at: sourceURL, to: tempURL)
    } catch {
      NSLog("Glass Drive: recoverableReplace copyItem failed: %@", error.localizedDescription)
      return .failed
    }

    // The copy must be on disk before the destination goes to the Trash.
    let fd = Darwin.open(tempURL.path, O_RDONLY | O_CLOEXEC)
    guard fd >= 0 else {
      NSLog("Glass Drive: recoverableReplace open failed for %@: errno %d", tempURL.path, errno)
      return .failed
    }
    let synced = sync(fd) == 0
    let syncErrno = errno
    let closed = Darwin.close(fd) == 0
    guard synced && closed else {
      NSLog("Glass Drive: recoverableReplace flush failed for %@: errno %d", tempURL.path, synced ? errno : syncErrno)
      return .failed
    }

    if fm.fileExists(atPath: destinationPath) {
      do {
        try fm.trashItem(at: destURL, resultingItemURL: nil)
      } catch {
        NSLog("Glass Drive: recoverableReplace trashItem failed for %@: %@", destinationPath, error.localizedDescription)
        return .failed
      }
    }

    guard Darwin.rename(tempURL.path, destURL.path) == 0 else {
      return .failed
    }
    committed = true

    let renameSynced = syncDirectory(parentURL, sync: sync)
    if moveSource {
      guard renameSynced else { return .replacedSourceKept }
      do {
        try fm.removeItem(at: sourceURL)
      } catch {
        NSLog("Glass Drive: recoverableReplace removeItem failed for %@: %@", sourcePath, error.localizedDescription)
        return .replacedSourceKept
      }
      _ = syncDirectory(sourceURL.deletingLastPathComponent(), sync: sync)
    }
    return .replaced
  }

  static func inspectPathCapabilities(atPath destinationPath: String) -> [String: Any] {
    let fm = FileManager.default
    let targetURL = URL(fileURLWithPath: destinationPath)
    let parentURL = targetURL.deletingLastPathComponent()
    let targetName = targetURL.lastPathComponent
    let exists = fm.fileExists(atPath: destinationPath)

    var existingAncestor = parentURL
    while !fm.fileExists(atPath: existingAncestor.path) {
      let next = existingAncestor.deletingLastPathComponent()
      if next.path == existingAncestor.path { break }
      existingAncestor = next
    }

    func isImmutable(_ url: URL) -> Bool {
      do {
        let values = try url.resourceValues(forKeys: [.isUserImmutableKey, .isSystemImmutableKey])
        return (values.isUserImmutable == true) || (values.isSystemImmutable == true)
      } catch {
        NSLog("Glass Drive: inspectPathCapabilities immutable check failed for %@: %@", url.path, error.localizedDescription)
        return false
      }
    }

    let isWritable: Bool
    if exists {
      isWritable = fm.isWritableFile(atPath: destinationPath) && !isImmutable(targetURL)
    } else {
      isWritable = fm.isWritableFile(atPath: existingAncestor.path) && !isImmutable(existingAncestor)
    }

    var volumeValues: URLResourceValues?
    do {
      volumeValues = try existingAncestor.resourceValues(forKeys: [
        .volumeSupportsCaseSensitiveNamesKey,
        .volumeAvailableCapacityForImportantUsageKey,
        .volumeAvailableCapacityKey,
      ])
    } catch {
      NSLog("Glass Drive: inspectPathCapabilities volume resourceValues failed for %@: %@", existingAncestor.path, error.localizedDescription)
    }
    let isCaseSensitiveVolume = volumeValues?.volumeSupportsCaseSensitiveNames ?? false

    var hasCaseOnlyCollision = false
    var collidingName: String?
    if !targetName.isEmpty, fm.fileExists(atPath: parentURL.path) {
      do {
        let entries = try fm.contentsOfDirectory(atPath: parentURL.path)
        for entry in entries where entry != targetName {
          if entry.caseInsensitiveCompare(targetName) == .orderedSame {
            hasCaseOnlyCollision = true
            collidingName = entry
            break
          }
        }
      } catch {
        NSLog("Glass Drive: inspectPathCapabilities contentsOfDirectory failed for %@: %@", parentURL.path, error.localizedDescription)
      }
    }

    let availableBytes: Int64?
    if let important = volumeValues?.volumeAvailableCapacityForImportantUsage, important > 0 {
      availableBytes = important
    } else if let standard = volumeValues?.volumeAvailableCapacity {
      availableBytes = Int64(standard)
    } else {
      availableBytes = nil
    }

    var payload: [String: Any] = [
      "exists": exists,
      "isWritable": isWritable,
      "isCaseSensitiveVolume": isCaseSensitiveVolume,
      "hasCaseOnlyCollision": hasCaseOnlyCollision,
    ]
    if let collidingName {
      payload["collidingName"] = collidingName
    }
    if let availableBytes {
      payload["availableBytes"] = NSNumber(value: availableBytes)
    }
    return payload
  }

  static func resolveQuickLookSelection(
    filePaths: [String],
    initialIndex: Int,
    fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
  ) -> (urls: [URL], initialIndex: Int) {
    var existingURLs: [URL] = []
    var resolvedInitialIndex = 0
    var matchedTarget = false

    for (index, path) in filePaths.enumerated() where !path.isEmpty && fileExists(path) {
      if index == initialIndex {
        resolvedInitialIndex = existingURLs.count
        matchedTarget = true
      }
      existingURLs.append(URL(fileURLWithPath: path))
    }
    if !matchedTarget, !existingURLs.isEmpty {
      resolvedInitialIndex = min(max(0, initialIndex), existingURLs.count - 1)
    }
    return (existingURLs, resolvedInitialIndex)
  }

  private func presentQuickLook(
    filePaths: [String],
    initialIndex: Int,
    result: @escaping FlutterResult
  ) {
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      let selection = Self.resolveQuickLookSelection(
        filePaths: filePaths,
        initialIndex: initialIndex
      )
      let existingURLs = selection.urls
      let resolvedInitialIndex = selection.initialIndex
      DispatchQueue.main.async {
        guard let self = self, !existingURLs.isEmpty else {
          result(nil)
          return
        }

        self.quickLookController.updatePreviewURLs(
          existingURLs,
          initialIndex: resolvedInitialIndex
        )

        if let window = self.window, !window.isKeyWindow {
          window.makeKeyAndOrderFront(nil)
        }

        guard let panel = QLPreviewPanel.shared() else {
          result(nil)
          return
        }
        panel.updateController()
        panel.dataSource = self.quickLookController
        panel.delegate = self.quickLookController
        panel.reloadData()
        panel.currentPreviewItemIndex = self.quickLookController.currentPreviewItemIndex
        if !panel.isVisible {
          panel.makeKeyAndOrderFront(nil)
        } else {
          panel.orderFront(nil)
        }
        result(nil)
      }
    }
  }

  // MARK: - Open With

  /// Fast, zero-disk-I/O LaunchServices lookup by filename extension via UTType.
  /// Never touches the NFS mount, so "Open With" is ready on the very first right-click.
  static func openWithApps(forExtension rawExtension: String) -> [[String: Any]] {
    let ext = rawExtension
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .trimmingCharacters(in: CharacterSet(charactersIn: "."))
      .lowercased()
    guard !ext.isEmpty, let contentType = UTType(filenameExtension: ext) else {
      return []
    }
    let workspace = NSWorkspace.shared
    return collectOpenWithEntries(
      defaultURL: workspace.urlForApplication(toOpen: contentType),
      allURLs: workspace.urlsForApplications(toOpen: contentType)
    )
  }

  static func openWithApps(forFileAtPath filePath: String) -> [[String: Any]] {
    let trimmed = filePath.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, FileManager.default.fileExists(atPath: trimmed) else {
      return []
    }
    let fileURL = URL(fileURLWithPath: trimmed)
    let workspace = NSWorkspace.shared
    return collectOpenWithEntries(
      defaultURL: workspace.urlForApplication(toOpen: fileURL),
      allURLs: workspace.urlsForApplications(toOpen: fileURL)
    )
  }

  private static func collectOpenWithEntries(
    defaultURL: URL?,
    allURLs: [URL]
  ) -> [[String: Any]] {
    var entries: [[String: Any]] = []
    var seenPaths = Set<String>()

    if let defaultURL = defaultURL {
      let standardized = defaultURL.standardizedFileURL.path
      if FileManager.default.fileExists(atPath: standardized) {
        seenPaths.insert(standardized)
        entries.append(makeAppEntry(appURL: defaultURL, isDefault: true))
      }
    }

    var alternatives: [[String: Any]] = []
    for appURL in allURLs {
      let standardized = appURL.standardizedFileURL.path
      guard !seenPaths.contains(standardized),
            FileManager.default.fileExists(atPath: standardized) else {
        continue
      }
      seenPaths.insert(standardized)
      alternatives.append(makeAppEntry(appURL: appURL, isDefault: false))
    }

    alternatives.sort { lhs, rhs in
      let lhsName = lhs["name"] as? String ?? ""
      let rhsName = rhs["name"] as? String ?? ""
      let cmp = lhsName.localizedStandardCompare(rhsName)
      if cmp != .orderedSame {
        return cmp == .orderedAscending
      }
      return (lhs["path"] as? String ?? "") < (rhs["path"] as? String ?? "")
    }

    entries.append(contentsOf: alternatives)
    return entries
  }

  private static func makeAppEntry(appURL: URL, isDefault: Bool) -> [String: Any] {
    let standardizedPath = appURL.standardizedFileURL.path
    let bundle = Bundle(url: appURL)
    let bundleId = bundle?.bundleIdentifier ?? ""
    var name = FileManager.default.displayName(atPath: standardizedPath)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    if name.hasSuffix(".app") {
      name = String(name.dropLast(4))
    }
    if name.isEmpty {
      name = (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
        ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
        ?? appURL.deletingPathExtension().lastPathComponent
    }
    return [
      "name": name,
      "path": standardizedPath,
      "bundleId": bundleId,
      "isDefault": isDefault,
    ]
  }

  static func resolveExistingApplicationURL(atPath appPath: String) -> URL? {
    let trimmed = appPath.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, FileManager.default.fileExists(atPath: trimmed) else {
      return nil
    }
    return URL(fileURLWithPath: trimmed)
  }

  private func openFile(
    atPath filePath: String,
    withAppAtPath appPath: String,
    alreadyVerified: Bool = false,
    result: @escaping FlutterResult
  ) {
    // Both checks stat the disk, so neither may run on main. A caller that
    // already verified the file skips the second, NFS-bound, stat.
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      guard let self = self else {
        DispatchQueue.main.async { result(false) }
        return
      }
      let appURL = alreadyVerified || FileManager.default.fileExists(atPath: filePath)
        ? Self.resolveExistingApplicationURL(atPath: appPath)
        : nil
      guard let appURL = appURL else {
        DispatchQueue.main.async { result(false) }
        return
      }
      self.playerOpenCoordinator.enqueue(
        fileURL: URL(fileURLWithPath: filePath),
        appURL: appURL,
        completion: result
      )
    }
  }

  // MARK: - Native Context Menu

  private func presentContextMenu(
    x: Double,
    y: Double,
    items: [[String: Any]],
    openWithApps: [[String: Any]],
    result: @escaping FlutterResult
  ) {
    let showMenu: (Set<String>, [String: NSImage]) -> Void = { [weak self] existingAppPaths, appIcons in
      DispatchQueue.main.async { [weak self] in
        guard let self = self,
              let window = self.window,
              let contentView = window.contentView else {
          result(nil)
          return
        }
        let target = MenuSelectionTarget()
        let menu = Self.buildContextMenu(
          items: items,
          openWithApps: openWithApps,
          target: target,
          existingAppPaths: existingAppPaths,
          appIcons: appIcons
        )
        let localY = contentView.isFlipped ? CGFloat(y) : (contentView.bounds.height - CGFloat(y))
        let location = NSPoint(x: CGFloat(x), y: localY)
        let didSelect = withExtendedLifetime(target) {
          menu.popUp(positioning: nil, at: location, in: contentView)
        }
        (self.window as? MainFlutterWindow)?.resyncFlutterMouseButtons()
        result(didSelect ? target.selectedValue : nil)
      }
    }

    if openWithApps.isEmpty {
      showMenu([], [:])
      return
    }

    DispatchQueue.global(qos: .userInitiated).async {
      let appPaths = openWithApps.compactMap { $0["path"] as? String }.filter { !$0.isEmpty }
      let existingAppPaths = Set(Self.filterExistingPaths(appPaths))
      var appIcons: [String: NSImage] = [:]
      appIcons.reserveCapacity(existingAppPaths.count)
      for path in appPaths where existingAppPaths.contains(path) {
        let icon = NSWorkspace.shared.icon(forFile: path)
        icon.size = NSSize(width: 16, height: 16)
        appIcons[path] = icon
      }
      showMenu(existingAppPaths, appIcons)
    }
  }

  static func buildContextMenu(
    items: [[String: Any]],
    openWithApps: [[String: Any]],
    target: MenuSelectionTarget,
    existingAppPaths: Set<String>? = nil,
    appIcons: [String: NSImage]? = nil
  ) -> NSMenu {
    let menu = NSMenu()
    menu.autoenablesItems = false
    var attachedOpenWith = false

    for entry in items {
      let isSeparator = (entry["isSeparator"] as? Bool) ?? false
      if isSeparator {
        menu.addItem(NSMenuItem.separator())
        continue
      }

      let id = entry["id"] as? String ?? ""
      let title = entry["title"] as? String ?? ""
      let enabled = (entry["enabled"] as? Bool) ?? true
      let shortcut = entry["shortcut"] as? String
      let checked = (entry["checked"] as? Bool) ?? false
      let children = entry["children"] as? [[String: Any]] ?? []

      if !children.isEmpty {
        let parentItem = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        parentItem.isEnabled = enabled
        parentItem.submenu = Self.buildContextMenu(
          items: children,
          openWithApps: [],
          target: target,
          existingAppPaths: existingAppPaths,
          appIcons: appIcons
        )
        menu.addItem(parentItem)
        continue
      }

      if id == "openWith" || id == "open_with" {
        attachedOpenWith = true
        let openWithItem = NSMenuItem(
          title: title.isEmpty ? "Open With" : title,
          action: nil,
          keyEquivalent: ""
        )
        openWithItem.isEnabled = enabled && !openWithApps.isEmpty
        openWithItem.submenu = buildOpenWithSubmenu(
          openWithApps: openWithApps,
          target: target,
          existingAppPaths: existingAppPaths,
          appIcons: appIcons
        )
        menu.addItem(openWithItem)
        continue
      }

      let item = NSMenuItem(
        title: title,
        action: #selector(MenuSelectionTarget.handleMenuItem(_:)),
        keyEquivalent: ""
      )
      item.target = target
      item.representedObject = id
      item.isEnabled = enabled && !id.isEmpty
      if checked { item.state = .on }
      applyShortcut(shortcut, to: item)
      menu.addItem(item)
    }

    if !attachedOpenWith && !openWithApps.isEmpty {
      let openWithItem = NSMenuItem(title: "Open With", action: nil, keyEquivalent: "")
      openWithItem.isEnabled = true
      openWithItem.submenu = buildOpenWithSubmenu(
        openWithApps: openWithApps,
        target: target,
        existingAppPaths: existingAppPaths,
        appIcons: appIcons
      )
      let insertIndex = menu.items.first.map {
        (($0.representedObject as? String) == "open" || ($0.representedObject as? String) == "play") ? 1 : 0
      } ?? 0
      menu.insertItem(openWithItem, at: min(insertIndex, menu.items.count))
    }

    return menu
  }

  private static func buildOpenWithSubmenu(
    openWithApps: [[String: Any]],
    target: MenuSelectionTarget,
    existingAppPaths: Set<String>? = nil,
    appIcons: [String: NSImage]? = nil
  ) -> NSMenu {
    let submenu = NSMenu(title: "Open With")
    submenu.autoenablesItems = false

    if openWithApps.isEmpty {
      let emptyItem = NSMenuItem(title: "No Applications Available", action: nil, keyEquivalent: "")
      emptyItem.isEnabled = false
      submenu.addItem(emptyItem)
      return submenu
    }

    var insertedDefaultSeparator = false
    for (index, app) in openWithApps.enumerated() {
      guard let appPath = app["path"] as? String, !appPath.isEmpty else {
        continue
      }
      let rawName = (app["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
      let name = (rawName?.isEmpty == false)
        ? rawName!
        : URL(fileURLWithPath: appPath).deletingPathExtension().lastPathComponent
      let isDefault = (app["isDefault"] as? Bool) ?? false
      let displayTitle = (isDefault && !name.hasSuffix("(Default)"))
        ? "\(name) (Default)"
        : name

      let subItem = NSMenuItem(
        title: displayTitle,
        action: #selector(MenuSelectionTarget.handleMenuItem(_:)),
        keyEquivalent: ""
      )
      subItem.target = target
      subItem.representedObject = "openWith:\(appPath)"
      subItem.isEnabled = existingAppPaths?.contains(appPath)
        ?? FileManager.default.fileExists(atPath: appPath)

      if let icon = appIcons?[appPath] ?? (appIcons == nil ? NSWorkspace.shared.icon(forFile: appPath) : nil) {
        icon.size = NSSize(width: 16, height: 16)
        subItem.image = icon
      }
      submenu.addItem(subItem)

      if isDefault && !insertedDefaultSeparator && index < openWithApps.count - 1 {
        submenu.addItem(NSMenuItem.separator())
        insertedDefaultSeparator = true
      }
    }

    return submenu
  }

  private static func applyShortcut(_ rawShortcut: String?, to item: NSMenuItem) {
    guard let raw = rawShortcut?.trimmingCharacters(in: .whitespacesAndNewlines),
          !raw.isEmpty else {
      return
    }
    var modifiers: NSEvent.ModifierFlags = []
    var remaining = raw

    if remaining.contains("⌘") {
      modifiers.insert(.command)
      remaining = remaining.replacingOccurrences(of: "⌘", with: "")
    }
    if remaining.contains("⇧") {
      modifiers.insert(.shift)
      remaining = remaining.replacingOccurrences(of: "⇧", with: "")
    }
    if remaining.contains("⌥") {
      modifiers.insert(.option)
      remaining = remaining.replacingOccurrences(of: "⌥", with: "")
    }
    if remaining.contains("⌃") {
      modifiers.insert(.control)
      remaining = remaining.replacingOccurrences(of: "⌃", with: "")
    }

    let key = remaining.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if key == "space" || key == "␣" {
      item.keyEquivalent = " "
      item.keyEquivalentModifierMask = modifiers
    } else if key == "↵" || key == "return" || key == "enter" {
      item.keyEquivalent = "\r"
      item.keyEquivalentModifierMask = modifiers
    } else if key == "⌫" || key == "delete" || key == "backspace" {
      item.keyEquivalent = "\u{8}"
      item.keyEquivalentModifierMask = modifiers
    } else if key == "←" {
      item.keyEquivalent = String(UnicodeScalar(NSLeftArrowFunctionKey)!)
      item.keyEquivalentModifierMask = modifiers
    } else if key == "→" {
      item.keyEquivalent = String(UnicodeScalar(NSRightArrowFunctionKey)!)
      item.keyEquivalentModifierMask = modifiers
    } else if key.count == 1 {
      item.keyEquivalent = key
      item.keyEquivalentModifierMask = modifiers
    }
  }

  // MARK: - Pasteboard File Operations

  static func writeFiles(_ filePaths: [String], to pasteboard: NSPasteboard) -> Bool {
    return writeURLs(filterExistingPaths(filePaths), to: pasteboard)
  }

  /// Writes paths already checked to exist; touches no file.
  static func writeURLs(_ existingPaths: [String], to pasteboard: NSPasteboard) -> Bool {
    let urls = existingPaths.map { URL(fileURLWithPath: $0) as NSURL }
    guard !urls.isEmpty else {
      return false
    }
    pasteboard.clearContents()
    return pasteboard.writeObjects(urls)
  }

  static func readFiles(from pasteboard: NSPasteboard) -> [String] {
    let urls = pasteboard.readObjects(
      forClasses: [NSURL.self],
      options: [.urlReadingFileURLsOnly: true]
    ) as? [URL] ?? []
    return urls.map(\.path).filter { !$0.isEmpty }
  }

  // MARK: - Drag Out & Image Normalization

  static func filterExistingPaths(
    _ filePaths: [String],
    fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
  ) -> [String] {
    // No trimming: a Drive name may begin or end with a space.
    return filePaths.filter { !$0.isEmpty && fileExists($0) }
  }

  private func resolvePickedThumbnailImage(at url: URL, result: @escaping FlutterResult) {
    DispatchQueue.global(qos: .userInitiated).async {
      let fm = FileManager.default
      let maxBytes = 20 * 1024 * 1024
      do {
        let attrs = try fm.attributesOfItem(atPath: url.path)
        if let size = (attrs[.size] as? NSNumber)?.intValue, size > maxBytes {
          DispatchQueue.main.async { result(url.path) }
          return
        }
      } catch {
        NSLog("Glass Drive: resolvePickedThumbnailImage attributesOfItem failed for %@: %@", url.path, error.localizedDescription)
      }

      var resolvedContentType: UTType?
      do {
        resolvedContentType = try url.resourceValues(forKeys: [.contentTypeKey]).contentType
      } catch {
        NSLog("Glass Drive: resolvePickedThumbnailImage resourceValues(contentType) failed for %@: %@", url.path, error.localizedDescription)
      }
      let utType = resolvedContentType ?? UTType(filenameExtension: url.pathExtension)
      if utType?.conforms(to: .jpeg) == true {
        DispatchQueue.main.async { result(url.path) }
        return
      }

      let tempDir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        .appendingPathComponent("glass_drive_custom_thumbs", isDirectory: true)
      do {
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
      } catch {
        NSLog("Glass Drive: resolvePickedThumbnailImage createDirectory failed for %@: %@", tempDir.path, error.localizedDescription)
      }
      let cutoff = Date().addingTimeInterval(-86400)
      do {
        let entries = try fm.contentsOfDirectory(
          at: tempDir,
          includingPropertiesForKeys: [.contentModificationDateKey],
          options: .skipsHiddenFiles
        )
        for entry in entries {
          do {
            if let mdate = try entry.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
               mdate < cutoff {
              do {
                try fm.removeItem(at: entry)
              } catch {
                NSLog("Glass Drive: resolvePickedThumbnailImage removeItem failed for %@: %@", entry.path, error.localizedDescription)
              }
            }
          } catch {
            NSLog("Glass Drive: resolvePickedThumbnailImage resourceValues(mdate) failed for %@: %@", entry.path, error.localizedDescription)
          }
        }
      } catch {
        NSLog("Glass Drive: resolvePickedThumbnailImage contentsOfDirectory failed for %@: %@", tempDir.path, error.localizedDescription)
      }

      let outURL = tempDir.appendingPathComponent("custom_\(UUID().uuidString).jpg")
      if ThumbnailQuality.transcodeToJPEG(fromPath: url.path, toPath: outURL.path) {
        DispatchQueue.main.async { result(outURL.path) }
      } else {
        // Nothing readable to hand over: Dart must only ever see a JPEG.
        DispatchQueue.main.async {
          result(FlutterError(code: "unreadable_image", message: "Could not read \(url.lastPathComponent)", details: nil))
        }
      }
    }
  }

  static let dragExistenceTimeout: TimeInterval = 3

  @MainActor
  private func beginFileDrag(filePaths: [String], result: @escaping FlutterResult) {
    // No trimming: a Drive name may begin or end with a space.
    let trimmedCandidates = filePaths.filter { !$0.isEmpty }
    guard !trimmedCandidates.isEmpty, let window = self.window else {
      result(false)
      return
    }

    // Capture the active NSEvent on the main thread before hopping off main for fileExists.
    let current = NSApp.currentEvent
    let capturedEvent: NSEvent?
    if let e = current, e.type == .leftMouseDown || e.type == .leftMouseDragged {
      capturedEvent = e
    } else if let tracked = (window as? MainFlutterWindow)?.lastLeftMouseEvent,
              tracked.type == .leftMouseDown || tracked.type == .leftMouseDragged {
      capturedEvent = tracked
    } else {
      capturedEvent = nil
    }

    // A hung mount must not leave the call unanswered: give up after a
    // few seconds. Both answers run on main, isolated to DragContext.
    @MainActor final class DragContext {
      weak var plugin: HostBridgePlugin?
      let result: FlutterResult
      let capturedEvent: NSEvent?
      let fallbackPoint: NSPoint
      let windowNumber: Int
      private var answered = false

      init(
        plugin: HostBridgePlugin,
        result: @escaping FlutterResult,
        capturedEvent: NSEvent?,
        fallbackPoint: NSPoint,
        windowNumber: Int
      ) {
        self.plugin = plugin
        self.result = result
        self.capturedEvent = capturedEvent
        self.fallbackPoint = fallbackPoint
        self.windowNumber = windowNumber
      }

      func claim() -> Bool {
        guard !answered else { return false }
        answered = true
        return true
      }
    }

    let context = DragContext(
      plugin: self,
      result: result,
      capturedEvent: capturedEvent,
      fallbackPoint: window.mouseLocationOutsideOfEventStream,
      windowNumber: window.windowNumber
    )

    DispatchQueue.main.asyncAfter(deadline: .now() + Self.dragExistenceTimeout) {
      MainActor.assumeIsolated {
        guard context.claim() else { return }
        context.result(false)
      }
    }
    DispatchQueue.global(qos: .userInitiated).async {
      let existingPaths = Self.filterExistingPaths(trimmedCandidates)
      DispatchQueue.main.async {
        MainActor.assumeIsolated {
          guard context.claim() else { return }
          guard let plugin = context.plugin,
                !existingPaths.isEmpty,
                let window = plugin.window,
                let contentView = window.contentView else {
            context.result(false)
            return
          }

          let dragEvent = context.capturedEvent ?? NSEvent.mouseEvent(
            with: .leftMouseDragged,
            location: context.fallbackPoint,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: context.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1.0
          )
          // The existence check ran off main: if the button came up in the
          // meantime the gesture is over, and a session started now would
          // follow a mouse nobody is holding.
          guard let event = dragEvent, NSEvent.pressedMouseButtons & 1 != 0 else {
            context.result(false)
            return
          }

          let localPoint = contentView.convert(event.locationInWindow, from: nil)
          let draggingItems: [NSDraggingItem] = existingPaths.enumerated().map { index, path in
            let fileURL = URL(fileURLWithPath: path) as NSURL
            let item = NSDraggingItem(pasteboardWriter: fileURL)
            // Type icon from the extension: icon(forFile:) stats the mount on main.
            let fileType = UTType(filenameExtension: (path as NSString).pathExtension) ?? .data
            let icon = NSWorkspace.shared.icon(for: fileType)
            let iconSize = NSSize(width: 48, height: 48)
            icon.size = iconSize
            let offset = CGFloat(min(index, 4)) * 6.0
            let yOffset = contentView.isFlipped ? offset : -offset
            let dragRect = NSRect(
              x: localPoint.x - iconSize.width / 2.0 + offset,
              y: localPoint.y - iconSize.height / 2.0 + yOffset,
              width: iconSize.width,
              height: iconSize.height
            )
            item.setDraggingFrame(dragRect, contents: icon)
            return item
          }

          let session = contentView.beginDraggingSession(
            with: draggingItems,
            event: event,
            source: plugin
          )
          session.animatesToStartingPositionsOnCancelOrFail = true
          session.draggingFormation = existingPaths.count > 1 ? .pile : .default
          context.result(true)
        }
      }
    }
  }

  // MARK: - File & Folder Pickers

  private func presentOpenPanelForDirectory(
    initialDirectory: String?,
    result: @escaping FlutterResult
  ) {
    let showPanel: (URL?) -> Void = { [weak self] resolvedDirectoryURL in
      DispatchQueue.main.async { [weak self] in
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        if let resolvedDirectoryURL {
          panel.directoryURL = resolvedDirectoryURL
        }

        let handleResponse: (NSApplication.ModalResponse) -> Void = { response in
          guard response == .OK else {
            result(nil)
            return
          }
          result(panel.url?.path)
        }

        if let window = self?.window {
          panel.beginSheetModal(for: window, completionHandler: handleResponse)
        } else {
          panel.begin(completionHandler: handleResponse)
        }
      }
    }

    if let initial = initialDirectory, !initial.isEmpty {
      DispatchQueue.global(qos: .userInitiated).async {
        let resolvedURL = FileManager.default.fileExists(atPath: initial)
          ? URL(fileURLWithPath: initial, isDirectory: true)
          : nil
        showPanel(resolvedURL)
      }
    } else {
      showPanel(nil)
    }
  }

  // MARK: - User Notifications

  private func deliverUserNotification(
    title: String,
    body: String,
    identifier: String?,
    result: @escaping FlutterResult
  ) {
    DispatchQueue.main.async { [weak self] in
      guard let self = self else {
        result(nil)
        return
      }
      guard self.window?.isKeyWindow != true else {
        result(nil)
        return
      }
      guard Bundle.main.bundleIdentifier != nil else {
        result(nil)
        return
      }

      let center = UNUserNotificationCenter.current()
      let sendContent = {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let requestId = identifier.flatMap { $0.isEmpty ? nil : $0 } ?? UUID().uuidString
        let request = UNNotificationRequest(
          identifier: requestId,
          content: content,
          trigger: nil
        )
        center.add(request) { error in
          DispatchQueue.main.async {
            result(error.map(Self.notificationError))
          }
        }
      }

      center.getNotificationSettings { settings in
        switch settings.authorizationStatus {
        case .authorized, .provisional:
          sendContent()
        case .notDetermined:
          center.requestAuthorization(options: [.alert, .sound]) { granted, error in
            if let error = error {
              DispatchQueue.main.async {
                result(Self.notificationError(error))
              }
            } else if granted {
              sendContent()
            } else {
              DispatchQueue.main.async {
                result(nil)
              }
            }
          }
        case .denied:
          DispatchQueue.main.async {
            result(nil)
          }
        @unknown default:
          DispatchQueue.main.async {
            result(nil)
          }
        }
      }
    }
  }

  private static func notificationError(_ error: Error) -> FlutterError {
    FlutterError(code: "NOTIFICATION_FAILED", message: error.localizedDescription, details: nil)
  }

  private func resolvePlayerAppURL(_ playerAppPath: String?) -> URL? {
    guard let raw = playerAppPath?.trimmingCharacters(in: .whitespacesAndNewlines),
          !raw.isEmpty else {
      return nil
    }
    let fm = FileManager.default
    if fm.fileExists(atPath: raw) {
      return URL(fileURLWithPath: raw)
    }
    let normalizedName = raw.lowercased()
    if normalizedName == "iina" || normalizedName.hasSuffix("/iina.app") {
      return NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.colliderli.iina")
    }
    if normalizedName == "vlc" || normalizedName.hasSuffix("/vlc.app") {
      return NSWorkspace.shared.urlForApplication(withBundleIdentifier: "org.videolan.vlc")
    }
    if normalizedName == "quicktime" || normalizedName == "quicktime player" ||
       normalizedName.hasSuffix("/quicktime player.app") {
      return NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.QuickTimePlayerX")
    }
    let appName = raw.hasSuffix(".app") ? raw : "\(raw).app"
    let appsCandidate = "/Applications/\(appName)"
    if !raw.contains("/"), fm.fileExists(atPath: appsCandidate) {
      return URL(fileURLWithPath: appsCandidate)
    }
    return nil
  }

  private func openInPlayer(
    filePath: String,
    playerAppPath: String?,
    alreadyVerified: Bool = false,
    result: @escaping FlutterResult
  ) {
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      guard let self = self else {
        DispatchQueue.main.async { result(false) }
        return
      }
      // Caller with alreadyVerified == true already resolved & verified the
      // mounted file in an isolate; skip a redundant NFS stat before launching.
      let exists = alreadyVerified || FileManager.default.fileExists(atPath: filePath)
      guard exists else {
        DispatchQueue.main.async { result(false) }
        return
      }
      let appURL = self.resolvePlayerAppURL(playerAppPath)
      self.playerOpenCoordinator.enqueue(
        fileURL: URL(fileURLWithPath: filePath),
        appURL: appURL,
        completion: result
      )
    }
  }

  private func openTerminalWithCommand(
    _ command: String,
    result: @escaping FlutterResult
  ) {
    let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)

    let scriptName = "glass_drive_cmd_\(UUID().uuidString.prefix(8)).command"
    let scriptURL = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent(scriptName)
    let scriptBody = """
    #!/bin/zsh
    rm -f "$0"
    \(trimmed)
    exec /bin/zsh -i
    """

    DispatchQueue.global(qos: .userInitiated).async {
      guard let appURL = NSWorkspace.shared.urlForApplication(
        withBundleIdentifier: "com.apple.Terminal"
      ) else {
        DispatchQueue.main.async { result(false) }
        return
      }
      let fm = FileManager.default
      do {
        try scriptBody.write(to: scriptURL, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)
      } catch {
        // No script, no command: report failure so the caller's clipboard
        // fallback runs instead of an empty Terminal.
        NSLog("Glass Drive: launchCommandInTerminal failed for %@: %@", scriptURL.path, error.localizedDescription)
        if fm.fileExists(atPath: scriptURL.path) {
          do {
            try fm.removeItem(at: scriptURL)
          } catch {
            NSLog("Glass Drive: launchCommandInTerminal error cleanup failed for %@: %@", scriptURL.path, error.localizedDescription)
          }
        }
        DispatchQueue.main.async { result(false) }
        return
      }

      DispatchQueue.main.async {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.open([scriptURL], withApplicationAt: appURL, configuration: config) { app, error in
          if error == nil && app != nil {
            DispatchQueue.main.async { result(true) }
          } else {
            DispatchQueue.global(qos: .utility).async {
              do {
                try FileManager.default.removeItem(at: scriptURL)
              } catch {
                NSLog("Glass Drive: launchCommandInTerminal cleanup failed for %@: %@", scriptURL.path, error.localizedDescription)
              }
              DispatchQueue.main.async { result(false) }
            }
          }
        }
      }
    }
  }
}

extension HostBridgePlugin: NSDraggingSource {
  func draggingSession(
    _ session: NSDraggingSession,
    sourceOperationMaskFor context: NSDraggingContext
  ) -> NSDragOperation {
    switch context {
    case .outsideApplication:
      return [.copy, .generic]
    case .withinApplication:
      return []
    @unknown default:
      return .copy
    }
  }

  func draggingSession(
    _ session: NSDraggingSession,
    endedAt screenPoint: NSPoint,
    operation: NSDragOperation
  ) {
    (window as? MainFlutterWindow)?.resyncFlutterMouseButtons()
  }
}
