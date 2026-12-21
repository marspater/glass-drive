import Cocoa
import Darwin
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {
  // The two bundle IDs still share the database, task journal and rclone
  // backend. Hold an OS-owned lock for the entire process, before Flutter
  // can restore or enqueue tasks. Never unlink the lock file: another
  // process could acquire a different inode while the original is locked.
  @MainActor private static var backendLockFD: Int32 = -1

  @MainActor static func acquireBackendOwnership() -> Bool {
    if backendLockFD >= 0 { return true }
    let directory = FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Library/Application Support/DriveGallery", isDirectory: true)
    do {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    } catch {
      return false
    }
    let path = directory.appendingPathComponent("backend-owner.lock").path
    let fd = Darwin.open(path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
    guard fd >= 0 else { return false }
    guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
      Darwin.close(fd)
      return false
    }

    // Older installed builds do not know about the lock. Refuse to start
    // alongside a visible peer as a migration safeguard.
    let ownPID = ProcessInfo.processInfo.processIdentifier
    let peer = NSWorkspace.shared.runningApplications.contains { app in
      guard app.processIdentifier != ownPID, let id = app.bundleIdentifier else { return false }
      return id == "com.marspater.driveGlass" || id == "com.marspater.driveGlass.dev"
    }
    if peer {
      Darwin.close(fd)
      return false
    }
    backendLockFD = fd
    return true
  }

  // The red button hides the window (see MainFlutterWindow.windowShouldClose).
  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return false
  }

  override func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    if !flag, let window = mainFlutterWindow {
      if window.isMiniaturized {
        window.deminiaturize(nil)
      }
      window.makeKeyAndOrderFront(nil)
    }
    return true
  }

  @MainActor private var isStoppingBackend = false

  // The rclone backend lives only as long as the app: unload its LaunchAgent on
  // quit; the mount script's trap unmounts, and unfinished uploads stay cached.
  override func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    // A dev build may leave the mount active for the next production run.
    // A process without ownership must never stop another process's mount.
    guard Self.backendLockFD >= 0,
          Bundle.main.bundleIdentifier?.hasSuffix(".dev") != true
    else {
      return .terminateNow
    }
    guard !isStoppingBackend else {
      return .terminateLater
    }
    isStoppingBackend = true

    let uid = getuid()
    DispatchQueue.global(qos: .userInitiated).async {
      let task = Process()
      task.executableURL = URL(fileURLWithPath: "/bin/launchctl")
      task.arguments = ["bootout", "gui/\(uid)/com.marspater.rclone-gdrive"]
      let done = DispatchSemaphore(value: 0)
      task.terminationHandler = { _ in done.signal() }
      do {
        try task.run()
        if done.wait(timeout: .now() + 3.0) == .timedOut {
          NSLog("Timed out stopping Glass Drive backend; continuing termination")
          if task.isRunning {
            task.terminate()
          }
        }
      } catch {
        NSLog("Could not stop Glass Drive backend: %@", String(describing: error))
      }
      DispatchQueue.main.async {
        NSApp.reply(toApplicationShouldTerminate: true)
      }
    }
    return .terminateLater
  }

  override func applicationWillTerminate(_ notification: Notification) {
    (mainFlutterWindow as? MainFlutterWindow)?.prepareForTermination()
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }
}
