#!/bin/zsh
# Reproduces the numbers in ../embeddings.md. Usage: run.sh <empty scratch dir>. Prints counts and timings only.
# Reads the live library through an immutable copy and the thumbnail cache read-only; writes only into the scratch dir.
set -e
H=${0:A:h}; cd "$1"
L="$HOME/Library/Application Support/DriveGallery"; T="$L/thumbs"
sqlite3 "file:$L/library.db?immutable=1" "VACUUM INTO 'lib.db'"
sqlite3 lib.db "select substr(f.mime_type,1,5), l.thumb_status, count(*) from files f join file_local l on l.file_id=f.id where f.in_my_drive=1 and f.trashed=0 group by 1,2"
# every cached thumbnail: path, md5 (or a unique stand-in), mime class
sqlite3 -separator '|' lib.db "select l.file_id, coalesce(f.md5,'none'||f.id), substr(f.mime_type,1,5) from file_local l join files f on f.id=l.file_id where l.thumb_status='ok'" |
  while IFS='|' read id m t; do [ -f "$T/$id.jpg" ] && print -r -- "$T/$id.jpg|$m|$t"; done > list.txt
cut -d'|' -f1 list.txt > all.txt; cut -d'|' -f2 list.txt > md5.txt
mkdir -p img; grep '|image$' list.txt | cut -d'|' -f1 > img/all.txt; grep '|image$' list.txt | cut -d'|' -f2 > img/md5.txt
sqlite3 lib.db "select name from files where in_my_drive=1 and trashed=0" > names.txt
# one file per md5; 200 seeded-random for the mixed set, all of them for images
uniq() { python3 -I -c "import random,sys;p=open(sys.argv[1]+'/all.txt').read().splitlines();m=open(sys.argv[1]+'/md5.txt').read().splitlines();s=set();u=[a for a,b in zip(p,m) if not (b in s or s.add(b))];random.seed(9);k=int(sys.argv[2]);print('\n'.join(random.sample(u,k) if k else u))" "$@"; }
uniq . 200 > sample200.txt; uniq img 0 > img/uniq.txt
for x in fp backfill analyze names; do swiftc -O "$H/$x.swift" -o $x 2>/dev/null; done
dart compile exe "$H/cosine.dart" -o cosine >/dev/null
echo "== all thumbnails"; ./backfill < all.txt; ./analyze   # end-to-end cost, real-vector pair counts vs dHash
echo "== images only"; (cd img && ../backfill < all.txt && ../analyze && ../fp /dev/null < uniq.txt | grep -v NLEmbedding)
echo "== 200 mixed (network denied)"; sandbox-exec -p '(version 1)(allow default)(deny network*)' ./fp names.txt < sample200.txt
./names < names.txt
./cosine 768; ./cosine 768 fp.bin
