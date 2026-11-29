import Cocoa
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {
  // The red button hides the window (see MainFlutterWindow.windowShouldClose).
  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return false
  }

  override func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    if !flag { mainFlutterWindow?.makeKeyAndOrderFront(nil) }
    return true
  }

  // The rclone backend lives only as long as the app: unload its LaunchAgent on
  // quit; the mount script's trap unmounts, and unfinished uploads stay cached.
  override func applicationWillTerminate(_ notification: Notification) {
    // A dev build runs beside the main app on the same rclone backend: it
    // must not unmount the drive the main app is using.
    if Bundle.main.bundleIdentifier?.hasSuffix(".dev") == true { return }
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/bin/launchctl")
    task.arguments = ["bootout", "gui/\(getuid())/com.marspater.rclone-gdrive"]
    try? task.run()
    task.waitUntilExit()
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }
}
