#!/usr/bin/env bash
# T6f read-only checks on the Buffalo + WALL-E Blu-ray. Nothing here authenticates,
# decrypts, changes a drive mode, or reads firmware. Disc files are parsed in memory; none is kept.
set -u
O=${1:?OUTDIR}; SG=${2:?SGDEV}; SR=${3:?SRDEV}
f=$O/t6f-checks.txt
stamp() { date -u +%FT%TZ; }
run() { { echo "\$ $*"; "$@" 2>&1; echo "[exit $?]"; echo; } >>"$f"; }
printf 'captured_utc: %s\ndevice: %s %s\n\n' "$(stamp)" "$SG" "$SR" >"$f"

echo '## Identity (#7)' >>"$f"
run sg_inq -H -l 255 "$SG"
run sg_inq -l 255 "$SG"
run sg_inq --vpd --page=0x00 "$SG"
run sg_vpd --page=0x80 "$SG"
run sg_vpd --page=0x83 "$SG"
for feat in 0x0108 0x010c 0x010d; do
  run sg_get_config --readonly --rt=2 --starting=$feat "$SG"
  run sg_get_config --readonly --rt=2 --starting=$feat --hex "$SG"
done
run lsusb -t
run sudo -n lsusb -v -d 0411:0386

echo '## Disc structures (#6)' >>"$f"
# READ DISC STRUCTURE (0xAD), media type BD (01), format FFh: list of supported structures.
run sg_raw --readonly -v -r 256 "$SG" ad 01 00 00 00 00 00 ff 01 00 00 00
# Format 00h: disc information (control; no AACS).
run sg_raw --readonly -v -r 4100 "$SG" ad 01 00 00 00 00 00 00 10 04 00 00
# Format 80h: AACS Volume Identifier. AGID field (byte 10) = 0; no REPORT KEY / SEND KEY exchange precedes it.
run sg_raw --readonly -v -r 36 "$SG" ad 01 00 00 00 00 00 80 00 24 00 00
echo "## Disc files (#4, #5): $(stamp)" >>"$f"
M=/mnt/t6f-disc; sudo -n mkdir -p $M
if sudo -n mount -o ro -t udf "$SR" $M 2>>"$f"; then
  run python3 -I "$(dirname "$0")/t6f-parse.py" $M
  sudo -n umount $M
else
  echo '[disc mount failed]' >>"$f"
fi
echo "done_utc: $(stamp)" >>"$f"
