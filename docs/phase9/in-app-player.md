# Phase 9 proposal: In-app player

**Recommendation: build later, behind a 1-day spike.** 3,678 of 3,689 My Drive videos (99.7 %) are in a container that AVFoundation opens (MP4 or MOV). Whether they actually decode, and whether an AVKit view can take input inside the Flutter window, is not measured. Run the spike below, then decide.

## What it is

Videos play inside the Glass Drive window instead of IINA, with native controls, full screen, Picture in Picture, next/previous in gallery order, and resume.

## How it would work here

- **Native:** `macos/Runner/PlayerView.swift`, an `AVPlayerView` behind a `FlutterPlatformViewFactory` (the `GlassSurfaceView.swift` pattern), plus a method channel: `load(path)`, `position`, `close`.
- **Data:** play the path `playVideo` already resolves. No schema change. Resume position goes in prefs, keyed by file id.
- **Entry point:** `AppState.playVideo` opens the player when `preferredPlayerApp` is "In app". Anything that is not MP4/MOV, and any item that fails to load or stalls, goes to IINA.
- **Overlap:** Phase 5 (Antigravity) owns the Play menu and Space and ⌘→. Phase 6 decides overlay or tab. Resume and watched state touch Phase 7 analytics. Keyboard focus moving between AppKit and Flutter will collide with those shortcuts.

## Measured cost on this library

Evidence: `docs/phase9/measure/in-app-player.sh` and `.sql`. They read a `VACUUM INTO` copy of `library.db` and print counts only. Scope is My Drive, not trashed: 4,904 files, of which 3,689 are videos (75 %) and 1,113 are images.

| Container | Videos | Size | AVFoundation container |
|---|---|---|---|
| MP4 (3,491 `.mp4` + 4 `.mpg4`) | 3,495 | 1,069.5 GB | yes |
| MOV | 183 | 51.3 GB | yes |
| MKV / WebM / WMV | 6 / 4 / 1 | 2.2 GB in all | no (11 files) |

- **Codecs:** not measured. The index has no codec, bit-depth or HDR field, and thumbnails come from Drive, so they prove nothing about local decode. Probing means reading the mount. The only evidence is Phase 2's 6 files: 4 H.264, 1 HEVC, 1 AV1 (in MKV). HEVC 10-bit, HDR, Dolby Vision, MPEG-4 Part 2 and the 4 `.mpg4` files are unquantified.
- **Risk flags from average bitrate (size ÷ duration):** 83 files are 4K or larger, and 31 of them run over 20 Mbit/s. 46 of the 1080p files run over 50 Mbit/s. None of these was tested.
- **TTFF:** comes from `docs/phase2/streaming.md`, with 128M chunks. Note what that cross-check covered:
  - It used 3 files (V1, V4, V6) and timed `AVAssetImageGenerator`, not `AVPlayer`.
  - Index-first files took about 1.1 s. MP4s with `moov` at the end took 1.9–2.0 s, the same as libmpv.
  - Warm re-opens are bimodal. 11 of 36 mount runs took 0.66–1.3 s instead of 35–75 ms, all on files with the index at the end.
  - AVPlayer seek, scrub and stall behaviour were not measured.
- **Stall:** 1 of 9 sequential reads on 128M read 39 MB, then nothing until the 120 s timeout. The cause is unexplained. In IINA that freezes a separate app. In-app, it is a frozen player in the main window, so stall detection and a timeout are required, not optional.
- **Binary size:** AVKit adds 0 MB. The libmpv stack adds 56 MB to a 49 MB app (media_kit route, XL, for 11 files: rejected). `video_player` plays the same formats as AVKit, but it is a new package and needs controls built in Flutter.

## Value for this owner

The value is not measured. `file_local.last_opened` holds 18 videos, all within about 2 hours on one day. It stores only the last open, with no count and no source. `markFileOpened` also runs when the launch fails. Usage cannot size the benefit yet. IINA already opens most videos in 1–2 s, so the claimed gain is staying in the gallery and next/previous, not speed. Against that: the days below, plus focus and shortcut conflicts with Phases 5–7.

## Spike (1 day, gate for the build)

1. **Input:** an `AVPlayerView` platform view that takes clicks, scrub and keys inside the Flutter window. `GlassSurfaceView` returns `nil` from `hitTest`, and no platform view here takes input yet.
2. **Stall:** an AVPlayer stall on the mount is detected (`timeControlStatus` waiting past N s), surfaces through the existing in-window `showToast` (never an NSAlert or OS dialog), and offers IINA.
3. **Codecs and seek:** reuse `tool/stream_bench/probe.swift` (`av` mode reports codec and seek times) on a sample: 4K, files over 50 Mbit/s, HEVC, `.mpg4`, MOV. This needs the owner's go-ahead to read from the mount, or a separate test rclone.

## Size estimate (estimates, not measured)

- **The platform view takes input:** M, about 4–6 days. About 200 lines of Swift and 250 of Dart, plus tests for the IINA routing rule.
- **The platform view does not take input:** the fallback is a native subview or child window from `MainFlutterWindow.swift`. Next/previous and the chrome then move to native, which means more Phase 5/6 overlap. Probably L.

## Privacy

Playback is local, from the existing mount. Nothing new goes to Google and no external service is used, so no toggle is needed. The new stored data is a resume position per file id, in local prefs. The IINA fallback hands the mount path to an external app, as the app already does today.
