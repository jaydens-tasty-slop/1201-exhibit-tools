#!/usr/bin/env bash
# T6f read 1: plain sector reads of the whole WALL-E Blu-ray into an image on the WALLEUSB stick.
# No authentication, no decryption. User-approved temporary image; delete after the PowerDVD test.
set -u
O=$HOME/bench/runs/2026-11-25/t6f-walle; IMG=/mnt/walleusb/wall-e-bd.img; f=$O/read1.txt
{ echo "start_utc: $(date -u +%FT%TZ)"; ddrescue --version | head -1
  echo "kernel size: $(( $(cat /sys/block/sr0/size) * 512 )) bytes"
  echo "\$ ddrescue -b 2048 -d -n --log-events=read1.events --log-rates=read1.rates /dev/sr0 $IMG read1.map"; } > "$f"
ddrescue -b 2048 -d -n --log-events="$O/read1.events" --log-rates="$O/read1.rates" /dev/sr0 "$IMG" "$O/read1.map" >> "$f" 2>&1
echo "[ddrescue exit $?]" >> "$f"
ddrescuelog -b 2048 -t "$O/read1.map" >> "$f" 2>&1
echo "end_read_utc: $(date -u +%FT%TZ)" >> "$f"
ls -l "$IMG" >> "$f"
sha256sum "$IMG" | tee "$O/wall-e-bd.img.sha256" >> "$f"
echo "end_utc: $(date -u +%FT%TZ)" >> "$f"
