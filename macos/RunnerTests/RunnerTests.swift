import AppKit
import FlutterMacOS
import Testing
@testable import Glass_Drive

struct RunnerTests {

  private func makeTempFile(name: String, contents: String = "test") throws -> URL {
    let dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("glass_drive_tests_\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let fileURL = dir.appendingPathComponent(name)
    try contents.write(to: fileURL, atomically: true, encoding: .utf8)
    return fileURL
  }

  @Test func openWithLookupReturnsDefaultAndSortedAlternatives() throws {
    let fileURL = try makeTempFile(name: "sample.txt")
    defer { try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent()) }

    let apps = HostBridgePlugin.openWithApps(forFileAtPath: fileURL.path)
    #expect(!apps.isEmpty)

    let defaultEntries = apps.filter { ($0["isDefault"] as? Bool) == true }
    #expect(defaultEntries.count <= 1)
    if defaultEntries.count == 1 {
      #expect((apps.first?["isDefault"] as? Bool) == true)
    }

    var seenPaths = Set<String>()
    for entry in apps {
      let name = entry["name"] as? String ?? ""
      let path = entry["path"] as? String ?? ""
      #expect(!name.isEmpty)
      #expect(!path.isEmpty)
      #expect(FileManager.default.fileExists(atPath: path))
      #expect(seenPaths.insert(path).inserted)
    }

    let alternativeNames = apps
      .filter { ($0["isDefault"] as? Bool) == false }
      .compactMap { $0["name"] as? String }
    let sortedNames = alternativeNames.sorted {
      $0.localizedStandardCompare($1) == .orderedAscending
    }
    #expect(alternativeNames == sortedNames)
  }

  @Test func openWithHandlesMissingFileAndMissingAppCleanly() {
    let apps = HostBridgePlugin.openWithApps(forFileAtPath: "/nonexistent/glass_drive_missing.txt")
    #expect(apps.isEmpty)
    #expect(HostBridgePlugin.resolveExistingApplicationURL(atPath: "/nonexistent/Missing.app") == nil)
  }

  @Test func pasteboardFileURLRoundTrip() throws {
    let firstURL = try makeTempFile(name: "clip_one.txt", contents: "one")
    let secondURL = try makeTempFile(name: "clip_two.txt", contents: "two")
    defer {
      try? FileManager.default.removeItem(at: firstURL.deletingLastPathComponent())
      try? FileManager.default.removeItem(at: secondURL.deletingLastPathComponent())
    }

    let pasteboard = NSPasteboard.withUniqueName()
    defer { pasteboard.releaseGlobally() }

    let wrote = HostBridgePlugin.writeFiles([firstURL.path, secondURL.path], to: pasteboard)
    #expect(wrote)

    let readPaths = HostBridgePlugin.readFiles(from: pasteboard)
    let expected = [
      firstURL.resolvingSymlinksInPath().path,
      secondURL.resolvingSymlinksInPath().path,
    ]
    let normalizedRead = readPaths.map {
      URL(fileURLWithPath: $0).resolvingSymlinksInPath().path
    }
    #expect(normalizedRead == expected)

    let emptyWrite = HostBridgePlugin.writeFiles(["/nonexistent/nope.mov"], to: pasteboard)
    #expect(!emptyWrite)
  }

  @Test func quickLookControllerSupportsMultiURLAndArrowNavigation() throws {
    let controller = QuickLookPreviewController()
    #expect(controller.numberOfPreviewItems(in: nil) == 0)
    #expect(controller.previewPanel(nil, previewItemAt: 0) == nil)

    let u1 = URL(fileURLWithPath: "/tmp/a.mp4")
    let u2 = URL(fileURLWithPath: "/tmp/b.mp4")
    let u3 = URL(fileURLWithPath: "/tmp/c.mp4")

    controller.updatePreviewURLs([u1, u2, u3], initialIndex: 1)
    #expect(controller.numberOfPreviewItems(in: nil) == 3)
    #expect(controller.currentPreviewItemIndex == 1)
    #expect((controller.previewPanel(nil, previewItemAt: 0) as? URL) == u1)
    #expect((controller.previewPanel(nil, previewItemAt: 1) as? URL) == u2)
    #expect((controller.previewPanel(nil, previewItemAt: 2) as? URL) == u3)
    #expect(controller.previewPanel(nil, previewItemAt: 3) == nil)

    // Right arrow moves forward, clamped at last item.
    if let rightEvent = NSEvent.keyEvent(
      with: .keyDown,
      location: .zero,
      modifierFlags: [],
      timestamp: 0,
      windowNumber: 0,
      context: nil,
      characters: "",
      charactersIgnoringModifiers: "",
      isARepeat: false,
      keyCode: 124
    ) {
      #expect(controller.previewPanel(nil, handle: rightEvent))
      #expect(controller.currentPreviewItemIndex == 2)
      #expect(controller.previewPanel(nil, handle: rightEvent))
      #expect(controller.currentPreviewItemIndex == 2)
    }

    // Left arrow moves backward, clamped at index 0.
    if let leftEvent = NSEvent.keyEvent(
      with: .keyDown,
      location: .zero,
      modifierFlags: [],
      timestamp: 0,
      windowNumber: 0,
      context: nil,
      characters: "",
      charactersIgnoringModifiers: "",
      isARepeat: false,
      keyCode: 123
    ) {
      #expect(controller.previewPanel(nil, handle: leftEvent))
      #expect(controller.currentPreviewItemIndex == 1)
      #expect(controller.previewPanel(nil, handle: leftEvent))
      #expect(controller.currentPreviewItemIndex == 0)
      #expect(controller.previewPanel(nil, handle: leftEvent))
      #expect(controller.currentPreviewItemIndex == 0)
    }

    // Clamping out-of-range initialIndex and backwards-compatible single previewURL property.
    controller.updatePreviewURLs([u1, u2], initialIndex: 99)
    #expect(controller.currentPreviewItemIndex == 1)

    controller.previewURL = u3
    #expect(controller.numberOfPreviewItems(in: nil) == 1)
    #expect(controller.currentPreviewItemIndex == 0)
    #expect(controller.previewURL == u3)
  }

  @Test func contextMenuBuildsItemsAndOpenWithSubmenuWithIcons() throws {
    let fileURL = try makeTempFile(name: "menu.txt")
    defer { try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent()) }

    let apps = HostBridgePlugin.openWithApps(forFileAtPath: fileURL.path)
    let target = MenuSelectionTarget()
    let menu = HostBridgePlugin.buildContextMenu(
      items: [
        ["id": "open", "title": "Open", "enabled": true, "shortcut": "⌘O"],
        ["id": "openWith", "title": "Open With", "enabled": true],
        ["id": "sep1", "title": "", "isSeparator": true],
        ["id": "info", "title": "Get Info", "enabled": false, "shortcut": "⌘I"],
      ],
      openWithApps: apps,
      target: target
    )

    #expect(menu.items.count == 4)
    #expect(menu.items[0].keyEquivalent == "o")
    #expect(menu.items[0].keyEquivalentModifierMask.contains(.command))
    #expect(menu.items[1].hasSubmenu)
    #expect(menu.items[2].isSeparatorItem)
    #expect(!menu.items[3].isEnabled)

    if let firstAppItem = menu.items[1].submenu?.items.first {
      #expect((firstAppItem.representedObject as? String)?.hasPrefix("openWith:") == true)
      #expect(firstAppItem.image?.size == NSSize(width: 16, height: 16))
    }
  }
}
