# Phase 9 proposal: Drive full-text content search

**What it is.** An off-by-default switch. When it is on and the user presses Enter, the free text also goes to Drive (`files.list`, `q = fullText contains … and trashed = false`, `fields = nextPageToken,files(id)`). The returned ids are merged with local FTS5 hits by id, and Drive-only hits get a "content match" badge.

**Measured offline on a DB copy** (scratchpad folder `phase9/drive-fulltext/`: `measure.sql`, `namecheck.sql`). No `fullText` call has been made, so there is **no latency figure and no observed hit behaviour**.
- 15,891 live files. 4,904 are in My Drive. 10,962 are owned, unshared and under 1 top-level folder outside My Drive. A code comment calls these "Computers" backups, which fits the data but has not been checked against the API. The other 25 are shared files with no parent.
- Where hits can show: My Drive, All videos and Recently watched show videos only. All files filters to `in_my_drive = 1`. Shared (Web Only) shows every `in_my_drive = 0` row, including the 10,962. So the feature helps only in All files and Shared, and the chip appears only there.
- Candidates in All files: 97 Docs/PDF/Office/text files (2%, which Drive documents as indexed) and 1,113 images (23%, only if Drive's undocumented OCR reaches `fullText`). 3,690 videos gain nothing. In Shared: 4,560 text/code files.
- Is name search already enough? There is no query log to check against, because recent searches are not in the DB. As a proxy, 23 of the 97 have default-style or duplicate names, and 74 have distinct names. The real value depends on what the owner actually searches for.

**Drive behaviour.** Documented but not yet observed on this account:
- `fullText` matches name, description and content, so many hits will repeat local hits.
- It matches whole tokens, not prefixes like local FTS5, so the two result sets differ by design.
- `'"…"'` searches for an exact phrase.
- `pageSize` is at most 1000, and a page can come back short.

Undocumented, so only the spike can settle them: image OCR, and latency.

**Design limits.**
- Each Enter makes one call: `pageSize = 1000`, no follow-up page, 5 s timeout, through `_send` and the shared gate (10 reads per 2 s). Drive matches the whole account, so this page cap is what bounds the call count, not the index size.
- Ids outside the view, not yet synced, or past the page are never dropped silently. An inline line says "N more Drive matches not shown" (plus "truncated" when a next page exists). Unsynced ids appear after the next sync.
- Query building:
  - Each free term becomes `fullText contains '<t>'` and each phrase `fullText contains '"<p>"'`, joined by `and`, like FTS5's AND.
  - `\` and `'` are escaped. The value goes through `Uri.https`'s query map, which does the URL-encoding.
  - At most 8 terms of 100 characters each, with control characters removed.
  - Filters and negated terms are never sent. Negation is applied locally.
- UI: a switch in the settings sheet, a toolbar chip, and inline text under the search field. No dialog, snackbar or pop-up.

**Privacy.** The search terms are new data sent to Google, hence the visible switch and chip and the default of off. One leak exists today: `package:http`'s socket exception prints the full URI, and `_send`'s `IOException` branch stringifies it. `redactAndCap` strips only tokens. So offline, the `q=` terms would reach the local log through task errors. `fullTextIds` must replace every error with a fixed message and never log the terms, and a test checks this. There is no crash-reporting service and no external AI.

**Cost.** About 270 lines, 1.5 days, no new packages:

| Part | Lines |
|---|---:|
| Client and query builder | 40 |
| Builder tests | 50 |
| Merge and "not shown" count | 50 |
| State | 30 |
| Switch, chip, note | 40 |
| Merge and widget tests | 60 |

Not included: the spike, and waiting for Phase 7.

**Overlap and order.** Antigravity's Phases 5 to 7 own the toolbar and the settings sheet. Proposed split: Phase 9 owns the client and the merge, which can land at any time. The switch, chip and note land after Phase 7 merges. The owner confirms this.

**Gate (owner consent, the only owner-gated step).** A live spike of 10 queries with known answers: document phrases, words in images, a code word, a name-only word, and a file from Shared. The owner picks phrases that are not sensitive. The record keeps only hit/miss counts, `nextPageToken` presence and p50/max latency.

**Recommendation: undecided. Do not build or schedule until the spike.** The deciding facts (OCR, real hit sets, latency) are the unmeasured ones. If OCR works, or the owner searches document contents, this moves to "build next". If only the 97 documents gain, skip it.
