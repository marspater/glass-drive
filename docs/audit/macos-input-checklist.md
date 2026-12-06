# macOS Hardware Input Acceptance Checklist

Run this manual verification pass on physical macOS hardware (Apple Silicon MacBook trackpad + external scroll-wheel mouse) before release sign-off.

## 1. Dead-Keys & IME Composition (Polish / German / CJK)
- [ ] Switch macOS input source to **Polish Pro** and **German** in *System Settings → Keyboard → Input Sources*.
- [ ] In the search field and inline rename field, type Polish diacritics (`Option+a` → `ą`, `Option+e` → `ę`, `Option+l` → `ł`, `Option+z` → `ż`) and German dead-key sequences (`Option+u` then `a`/`o`/`u` → `ä`/`ö`/`ü`, `Option+s` → `ß`).
- [ ] Verify dead-key composition underlines/previews cleanly and committing does **not** trigger global single-key or `Option`-key shortcuts.
- [ ] Switch to an IME input source (e.g., **Japanese Romaji** or **Pinyin**), type a multi-character candidate, press `Space`/`Return` to commit, and verify `Esc` cancels composition without closing the active dialog/sheet.

## 2. Native macOS Text Editing Shortcuts
- [ ] `Option+Left` / `Option+Right`: moves caret by word in search, rename, and settings text fields.
- [ ] `Option+Shift+Left` / `Option+Shift+Right`: extends selection by word.
- [ ] `Cmd+Left` / `Cmd+Right`: moves caret to line start / end.
- [ ] `Option+Backspace` / `Option+Delete`: deletes previous / next word.
- [ ] `Cmd+Backspace`: deletes to start of line.
- [ ] `Cmd+Z` / `Shift+Cmd+Z`: undoes and redoes text edits cleanly.
- [ ] `Cmd+A` / `Cmd+C` / `Cmd+X` / `Cmd+V`: operates on the focused text field without leaking to file-list selection.

## 3. Horizontal Trackpad Scroll
- [ ] Two-finger horizontal swipe on horizontally scrollable views (e.g. filter/chip strips, wide tables, conflict review table) scrolls smoothly at 120Hz with momentum.
- [ ] Diagonal / slightly angled vertical trackpad swipes in the main grid/list do not accidentally trigger horizontal drift.
- [ ] Overlay scrollbar tracks horizontal/vertical position accurately without stealing pointer focus.

## 4. Shift + Scroll Wheel (External Mouse)
- [ ] Hold `Shift` and roll a stepped or smooth mouse scroll wheel over horizontally scrollable strips/tables: verify horizontal scrolling engages cleanly.
- [ ] Release `Shift` and roll the wheel: verify vertical scrolling resumes immediately with no stuck modifier state.
