#!/usr/bin/env bash
# T6f read 2: hash-only re-read of the whole WALL-E Blu-ray with dd. Nothing is written but the hash.
# Starts only after read 1 has finished with every sector rescued.
set -u
O=$HOME/bench/runs/2026-11-25/t6f-walle; f=$O/read2.txt
until grep -q '^end_utc' "$O/read1.txt" 2>/dev/null; do sleep 30; done
if ! ddrescuelog -b 2048 -D "$O/read1.map" >/dev/null 2>&1; then
  echo "read 1 did not rescue every sector; read 2 not started ($(date -u +%FT%TZ))" > "$f"; exit 0
fi
{ echo "start_utc: $(date -u +%FT%TZ)"
  echo '$ dd if=/dev/sr0 bs=1M iflag=direct | tee >(wc -c) | sha256sum'; } > "$f"
dd if=/dev/sr0 bs=1M iflag=direct 2>>"$f" | tee >(wc -c > "$O/read2.bytes") | sha256sum > "$O/read2.sha256"
echo "[dd exit ${PIPESTATUS[0]}]" >> "$f"
sleep 2; echo "bytes: $(cat "$O/read2.bytes")" >> "$f"; echo "read2 sha256: $(cat "$O/read2.sha256")" >> "$f"
echo "read1 sha256: $(cat "$O/wall-e-bd.img.sha256" 2>/dev/null)" >> "$f"
a=$(cut -c1-64 "$O/read2.sha256"); b=$(cut -c1-64 "$O/wall-e-bd.img.sha256" 2>/dev/null)
[ -n "$a" ] && [ "$a" = "$b" ] && echo "MATCH" >> "$f" || echo "NO MATCH" >> "$f"
echo "end_utc: $(date -u +%FT%TZ)" >> "$f"
