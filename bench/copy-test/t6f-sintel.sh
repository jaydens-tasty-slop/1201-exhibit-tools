#!/usr/bin/env bash
# T6f control: image the clear Sintel disc the same way as WALL-E (ddrescue to WALLEUSB), hash-only dd re-read,
# then mount the image read-only and run the stream test.
set -u
O=$HOME/bench/runs/2026-11-25/t6f-walle; IMG=/mnt/walleusb/sintel-bd.img; f=$O/sintel-read.txt
test -e "$IMG" && { echo "image exists; stop" > "$f"; exit 3; }
{ echo "start_utc: $(date -u +%FT%TZ)"; echo "\$ ddrescue -b 2048 -d -n /dev/sr0 $IMG sintel-read1.map"; } > "$f"
ddrescue -q -b 2048 -d -n --log-events="$O/sintel-read1.events" --log-rates="$O/sintel-read1.rates" /dev/sr0 "$IMG" "$O/sintel-read1.map" >> "$f" 2>&1
echo "[ddrescue exit $?]" >> "$f"; ddrescuelog -b 2048 -t "$O/sintel-read1.map" >> "$f" 2>&1
ls -l "$IMG" >> "$f"; sha256sum "$IMG" | tee "$O/sintel-bd.img.sha256" >> "$f"
echo "read1_end_utc: $(date -u +%FT%TZ)" >> "$f"
echo '$ dd if=/dev/sr0 bs=1M iflag=direct | sha256sum' >> "$f"
dd if=/dev/sr0 bs=1M iflag=direct 2>>"$f" | sha256sum > "$O/sintel-read2.sha256"; echo "[dd exit ${PIPESTATUS[0]}]" >> "$f"
a=$(cut -c1-64 "$O/sintel-read2.sha256"); b=$(cut -c1-64 "$O/sintel-bd.img.sha256")
echo "read2 sha256: $a" >> "$f"; [ "$a" = "$b" ] && echo MATCH >> "$f" || echo "NO MATCH" >> "$f"
M=/mnt/t6f-img; sudo -n mkdir -p $M
if sudo -n mount -o ro,loop -t udf "$IMG" $M 2>>"$f"; then
  (cd $M && find . -mindepth 1 -printf "%P\t%s\n" | sort) > "$O/sintel-image-listing.tsv"
  grep -P "\t" "$O/sintel-bd/disc.txt" | grep -P "^[^\t]+\t[0-9]+$" | grep -vP "^\t" | sort > "$O/sintel-disc-listing.tsv"
  diff -q "$O/sintel-disc-listing.tsv" "$O/sintel-image-listing.tsv" >/dev/null && echo "file listing: IDENTICAL to the disc ($(wc -l < "$O/sintel-image-listing.tsv") paths)" >> "$f" || { echo "file listing DIFFERS:"; diff "$O/sintel-disc-listing.tsv" "$O/sintel-image-listing.tsv" | head; } >> "$f"
  echo '$ python3 -I t6f-stream.py (on the image)' >> "$f"; python3 -I "$HOME/bench/t6f-stream.py" $M >> "$f" 2>&1
  sudo -n umount $M
else echo "image mount failed" >> "$f"; fi
echo "end_utc: $(date -u +%FT%TZ)" >> "$f"
