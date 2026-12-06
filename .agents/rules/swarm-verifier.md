---
trigger: always_on
description: "Automatic @verifier rejection rubric and worker enforcement for Glass Drive swarms."
---
# Glass Drive Swarm & `@verifier` Enforcement Rubric

Apply automatically in single-agent sessions and `/swarm` sessions (include this block in every worker and `@verifier` brief):

- Every worker must follow `.agents/rules/flutter-dart.md`, `.agents/rules/macos-swift.md`, and the installed Dart & Flutter plugin skills.
- Workers may NOT add `// ignore:` or `// ignore_for_file:` comments, weaken `analysis_options.yaml`, introduce `dynamic`, or swallow exceptions to make checks pass.
- `@verifier` (running on a stronger, different model than the workers) MUST reject and send back any diff that:
  1. Fails `dart format --output=none --set-exit-if-changed .`, `dart analyze --fatal-infos`, `flutter test`, or `xcodebuild test -workspace macos/Runner.xcworkspace -scheme Runner -destination 'platform=macOS'`.
  2. Leaves undisposed controllers, timers, or subscriptions; unguarded post-`await` `BuildContext` calls; or main-isolate SQLite or blocking I/O.
  3. Rewrites or regresses anything under "Already implemented — do not rewrite" in `glass-drive-audit-findings.md`.
