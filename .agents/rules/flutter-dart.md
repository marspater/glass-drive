---
trigger: glob
globs: "*.dart"
description: "Strict Dart & Flutter macOS engineering standards for Glass Drive."
---
# Dart & Flutter Best Practices
- No `dynamic` or untyped maps where a typed model/record fits.
- Never silence lints with `// ignore:` or `// ignore_for_file:` to make `dart analyze` pass, and never weaken `analysis_options.yaml`.
- Never swallow errors with empty `catch (_) {}`; log or surface failures cleanly.
- Keep `build()` pure and lightweight; use `const` constructors and narrow rebuild scopes.
- Never call synchronous SQLite, heavy JSON/tree parsing, or blocking disk I/O on the UI isolate.
- Pair every `StreamSubscription`, `Timer`, `FocusNode`, `AnimationController`, and `ScrollController` with deterministic `dispose()`/`cancel()` cleanup, and guard every post-`await` `BuildContext` use with `context.mounted`.
- Gate non-essential ambient tickers with `TickerMode`/window activity so idle CPU stays near 0%.
- Avoid `Opacity` over large static subtrees (no unnecessary `saveLayer()` passes).
- Atomic file writes must flush to disk before renaming over target files.
