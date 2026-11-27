-- Projected Drive traffic and time for N-frame sampling through the mount (128M chunks).
-- Per read position: 22 MB fetched (streaming.md c128M: 101 MB raw cell / 5 positions = 20; 119 MB player cell = 24).
-- Positions per video: open/header + N frames + 1 for index-at-end (upper bound: assume every file).
-- Time: open 1.27 s (player TTFF p50 c128M) + 1.04 s per further position (seek cold p50).
WITH v AS (SELECT size, duration_ms FROM files WHERE in_my_drive=1 AND trashed=0 AND mime_type LIKE 'video/%'),
n(frames) AS (VALUES (4),(8),(16)),
c AS (SELECT frames, size, MIN(size, (frames + 2) * 22e6) AS hi, MIN(size, (frames + 1) * 22e6) AS lo FROM v, n)
SELECT frames, COUNT(*) AS videos,
  ROUND(SUM(lo)/1e9) AS gb_lo, ROUND(SUM(hi)/1e9) AS gb_hi,
  ROUND(100.0*SUM(hi)/SUM(size),1) AS pct_of_library,
  SUM(size <= (frames + 2) * 22e6) AS read_whole,
  ROUND(COUNT(*)*(1.27 + (frames + 1)*1.04)/3600.0,1) AS hours_1_worker,
  ROUND(SUM(hi)/51.2e6/3600.0,1) AS hours_at_51MBs
FROM c GROUP BY frames;
