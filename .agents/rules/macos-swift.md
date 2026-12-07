---
trigger: glob
globs: "*.swift"
description: "macOS AppKit & Runner hygiene for Glass Drive."
---
# macOS Native Swift Rules
- Keep all `NSWindow`, `NSScreen`, and AppKit view updates strictly on the main thread (`@MainActor` / `DispatchQueue.main`).
- Use `[weak self]` in `NotificationCenter` observers and remove/clean up observers safely.
- Clamp restored window frames against active `NSScreen.screens` `visibleFrame` bounds.
- Do not break or rewrite existing `NSGlassEffectView` / `NSVisualEffectView` vibrancy, transparent full-size titlebar, traffic-light alignment, Dock reopen, or `⌘Q` termination behavior.
