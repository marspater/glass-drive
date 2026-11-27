-- Phase 9 in-app player: counts, sizes and usage only. Never selects names or paths.
.mode column
.headers on
-- Library scope: My Drive, not trashed.
SELECT count(*) files, sum(mime_type LIKE 'video/%') videos, sum(mime_type LIKE 'image/%') images,
  round(sum(size)/1e12,2) tb FROM files WHERE in_my_drive=1 AND trashed=0;
-- Videos by mime and extension (same scope, so rows add up to the table in the doc).
SELECT mime_type,
  lower(CASE WHEN instr(name,'.')>0 THEN replace(name, rtrim(name, replace(name,'.','')), '') ELSE '' END) ext,
  count(*) n, round(sum(size)/1e9,1) gb
FROM files WHERE mime_type LIKE 'video/%' AND in_my_drive=1 AND trashed=0 GROUP BY 1,2 ORDER BY n DESC;
-- Resolution and average bitrate (size / duration) of the AVFoundation set (MP4/MOV mime).
SELECT CASE WHEN height>=2160 OR width>=3840 THEN '4K+' WHEN height>=1080 OR width>=1920 THEN '1080'
            WHEN width>0 THEN '<1080' ELSE 'unknown' END res,
  count(*) n,
  sum(duration_ms>0 AND size*8.0/duration_ms/1000 > 20) over_20mbps,
  sum(duration_ms>0 AND size*8.0/duration_ms/1000 > 50) over_50mbps
FROM files WHERE mime_type IN ('video/mp4','video/quicktime') AND in_my_drive=1 AND trashed=0
GROUP BY 1 ORDER BY n DESC;
-- Usage: videos with a recorded open, and the time window the record covers (last open only, no count).
SELECT count(*) videos_opened, datetime(min(l.last_opened),'unixepoch') first_ts,
  datetime(max(l.last_opened),'unixepoch') last_ts
FROM file_local l JOIN files f ON f.id=l.file_id WHERE l.last_opened>0 AND f.mime_type LIKE 'video/%';
