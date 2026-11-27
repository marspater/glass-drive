# Bug Hunter Report

- Findings reviewed: 8
- Confirmed: 1
- Dismissed: 1
- Manual review: 6
- Unreviewed: 0

## Confirmed Bugs
- BUG-1 | Medium | lib/ui/widgets/drive_glass_shell.dart | Details panel no longer fills its column: AnimatedSwitcher default layout is a loose centred Stack, so the panel shrinks to content height and sits mid-column.
  Confidence: 95 (high) | INDEPENDENTLY_VERIFIED
  Analysis: Headless widget probe reproduces it: 138 px centred vs 780 px before the change.

## Manual Review
- BUG-2 | lib/ui/state/app_state.dart | With global generic art on, toggling one folder to mosaic turns the global setting off, flipping every other folder not in the per-folder set; the toast names one folder.
  Confidence: 90 (high)
  Analysis: Behaviour confirmed from code and is documented as intended; whether it is acceptable is a product decision.
- BUG-3 | lib/core/platform/macos_host_bridge.dart | hasUniformCorners early return removed: every native AppKitView glass surface is now wrapped in a Flutter ClipPath.
  Confidence: 60 (medium)
  Analysis: Diff fact confirmed. Cost and visual effect of path-clipping a platform view cannot be settled headlessly.
- BUG-4 | lib/core/platform/macos_host_bridge.dart | Flutter ContinuousRectangleBorder(r) and CALayer cornerCurve .continuous with the same r are different curves, so the native glass, Flutter tint and clip may not line up.
  Confidence: 65 (medium)
  Analysis: Both shape choices and the SDK alternatives confirmed in source. The visible mismatch needs a rendered comparison.
- BUG-5 | lib/ui/widgets/video_card.dart | ClipRRect replaced by ClipPath on the video card and the folder card, losing the rounded-rect fast path in a scrolling grid.
  Confidence: 50 (medium)
  Analysis: Swap confirmed. Whether it costs frames needs a scroll benchmark, not run here.
- BUG-6 | macos/Runner/GlassSurfaceView.swift | Sets cornerRadius/masksToBounds on the layers of NSGlassEffectContainerView and NSGlassEffectView, which AppKit owns; may clip the glass rim or shadow.
  Confidence: 50 (medium)
  Analysis: Diff fact confirmed. Effect on the rim is visual only.
- BUG-7 | lib/ui/widgets/drive_glass_shell.dart | Outgoing details panel and search popover stay hit-testable while fading out (about 160 ms) with their old callbacks.
  Confidence: 70 (medium)
  Analysis: Mechanism confirmed in code; not reproduced with a test. Needs a sub-200 ms second click.

## Dismissed Findings
- BUG-8 | lib/ui/state/app_state.dart | Duplicate-trash progress could stick after a failed check.
  Analysis: finally always clears the progress value after every check has settled.

## Unreviewed Findings
- None
