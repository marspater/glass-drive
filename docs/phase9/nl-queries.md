# Phase 9 proposal: natural-language queries (rules-based, offline)

**Recommendation: later.** A small grammar extension delivers most of the value, and the index has no capture dates, so the phrases an NL layer adds most ("last summer") can't be answered correctly yet.

## What it is
Typing "4k videos from last summer over 2GB" in the search field gets rewritten into the existing smart-search syntax (`4k size:>2gb year:…`) plus the Type filter, before the query runs. It's pure Dart regex rules, with no model and no network.

## How it would work here
- **Translator:** a new `lib/data/nl_query_translator.dart` (~150 lines) of ordered regex rules. It runs before `SmartSearchParser.parse` (`lib/data/smart_search_parser.dart`), and the SQL in `_appendSmartFilters` (`library_database.dart`) stays as is.
- **It can't be string-to-string.** "videos"/"photos" aren't in the grammar; they map to `FileQuery.kind` (`FileKindFilter`). So the entry point is `BrowserState`'s search setter (`lib/ui/state/browser_state.dart`, the `copyWith(searchQuery:)` path), which would set both `searchQuery` and `kind`.
- **UI:** `lib/ui/widgets/search_popover.dart` shows the translated filters as removable chips under the field. This is required, see Risks. That file already has quick-filter chips (4K, `size:>500mb`, …). Overlap: Antigravity's Phase 5–7 menu and filter work may touch the same popover.

## Measured cost on this library
The library copy was made with `VACUUM INTO`: 4,904 live My Drive files (3,689 videos, 1,113 images). Scripts are kept in `/private/tmp/claude-501/-Users-marspater--gemini-antigravity-scratch-glass-drive/58d7f85f-154c-4291-8d07-e6940369ab7f/scratchpad/phase9/nl-queries/` (`nl_translate.dart` is a ~40-rule prototype that imports the real parser; `heldout.dart` runs the held-out queries).

| Measure | Result |
|---|---|
| Tuning set (15 queries written alongside the rules), token match | **14/15** |
| Held-out set (10 queries, written after the rules were frozen, no re-tuning) | **3/10** |
| Result-level check, headline query | `year:` collapse returns **6** files; the real Jun–Aug window returns **0** (scored "OK" above anyway) |
| Translate + parse, warm (`dart run`, JIT) | **17.5 µs/query** |
| First call incl. regex compile (JIT) | **~2–8 ms**, once per launch |
| Resulting SQL on the library copy | **~1 ms** (same path as today) |

Why the held-out queries missed:
- Ranges ("between 1 and 5 minutes"), months, "an hour" (no number), superlatives ("largest"), synonyms ("ultra hd") and filler words.
- A negated year can't be expressed in the grammar at all (`-year:2020` becomes a text term).

Metadata the filters depend on:
- Dimensions are present on 4,734 of 4,904 files and duration on 3,624 of 3,689 videos, so resolution, size and duration filters work.
- Dates are the problem. **3,486 of 4,904** files have a `modified_time` in 2026, and **4,560 of 4,904** have a `created_time` in 2026. The schema has no capture-date column, so no date phrase maps to when footage was shot.

## Value for this owner
- Moderate at best. The owner already has chips for resolution, size and watched status, and the typed operators are short.
- The NL layer's unique win is dates, and the index can't answer those today.
- Most of the rest comes from three grammar tokens: `kind:video|image`, a date range `after:/before:YYYY-MM`, and `dur:1m..5m`. That's about 40 lines in the existing parser and needs no NL layer.

## Risks
- **Silent wrong results.** A word no rule consumes falls through as an AND'd FTS term. In the run, one leftover word matched 128 unrelated files, and others cut results to 0–2. Mitigation: always show the parsed filters back as chips.
- **Rules rot.** Each new phrasing needs a new rule, and held-out accuracy (3/10) shows coverage is shallow.
- **Date phrases mislead** until a capture-date field exists (from video metadata via Swift AVFoundation, or EXIF for images).

## Privacy
Fully offline; nothing is sent to Google or any AI service. The translator sees only the typed query, and no file names are logged.

## Size estimate
- Grammar tokens first: **~0.5 day** (parser plus tests).
- NL translator, interpreted-filter chips and tests: **~2 days**.
- Capture-date indexing, if wanted: a separate proposal.

**Recommendation: later.** First add `kind:`, a date-range operator and duration ranges to the grammar, plus capture-date indexing. Then revisit NL, which by then is a thin layer on top.
