# 1201 exhibit tools

Small scripts the petitioner (Jayden Milne, 1201@jayd.ml) used to produce the machine-generated
records printed in the appendices of the petitioner's Round 1 comments in the Copyright Office's Section 1201
rulemaking, docket 2026-4. Licensed AGPL-3.0 (see `LICENSE`).

None of these scripts decrypts anything, requests a key, or authenticates to a drive. They read,
list, hash, and record what a disc, drive, player or web page reports.

## bench/bench-capture.sh

Records a test computer's software and CPU, a drive's identity, a disc's layout (partition data,
file listing, title list), and a headless player's log when it opens a disc. Before any disc step it
audits the computer for disc-decryption software and stops if it finds any (function `decrypt_audit`).
Run: `bench/bench-capture.sh env OUT` ; `bench/bench-capture.sh disc OUT /dev/sr0 bd LABEL` ; `bench/bench-capture.sh play OUT /dev/sr0 bd LABEL 20`.
Subcommands `drive`, `scan` and `seal` are also available; run it with no arguments for usage.

## bench/dvd-css-check.sh

Reports whether a DVD carries CSS by reading the disc's copyright flag; it prints `CSS` or `NO CSS`.
Called by `bench-capture.sh disc ... dvd`. Run: `bench/dvd-css-check.sh --verbose /dev/sr0`.

## bench/dvd-title-css-probe.py

Lists a DVD-Video disc's titles and running times, and tests each title for CSS. It reads the drive's copyright
flag and region, reads the title table and each title's length from the disc's IFO files (which are never
scrambled), then asks the drive for evenly spaced 16-sector reads across each title's video files without
authenticating, and counts how many the drive refuses as scrambled (sense 5/6F/03). It issues only INQUIRY,
READ DVD STRUCTURE and READ(10); data read is discarded. Linux only; needs `isoinfo`.
Run: `python3 -I bench/dvd-title-css-probe.py /dev/sg1`.

## bench/win-capture.ps1

Records a Windows computer's version, firmware, CPU, SGX state, graphics, optical drives, and installed
disc-player software. Run (PowerShell): `.\bench\win-capture.ps1 -Out C:\bench\runs\DATE`.

## bench/pcap_summary.py

Summarizes a packet capture: packet count, and the DNS queries and answers for host names matching a pattern.
Run: `python3 -I bench/pcap_summary.py capture.pcapng 'intel|cyberlink'`.

## bench/copy-test/ (whole-disc test copy)

- `t6f-read1.sh`: reads a whole disc, sector by sector, into an image file with ddrescue and hashes it.
- `t6f-read2.sh`: reads the disc a second time with dd and compares the SHA-256 with the first read.
- `t6f-sintel.sh`: the same two reads and a check, run on an unprotected control disc.
- `t6f-checks.sh`: records the drive's identity and its answer to a request for the disc's Volume
  Identifier sent without authentication.
- `t6f-parse.py`: lists and hashes the disc's `AACS` directory files and samples the main video file at five points.
- `t6f-stream.py`: the same five-point sample on any mounted disc.

Run: `bash bench/copy-test/t6f-read1.sh` (the scripts hold the run's paths; edit `O=` and `IMG=` first);
`python3 -I bench/copy-test/t6f-stream.py /mnt/disc`.

## Third-party programs (not copied here)

Each record in the appendices names the program and version it came from. Programs used:

- VLC media player 3.0.23 (Linux), 3.0.24 (Steam Deck, macOS): https://www.videolan.org/vlc/
- GNU ddrescue 1.29 / 1.30: https://www.gnu.org/software/ddrescue/
- sg3_utils 2.48 (`sg_inq`, `sg_raw`, `sg_get_config`): https://sg.danny.cz/sg/
- xorriso 1.5.8: https://www.gnu.org/software/xorriso/
- dvd+rw-tools (`dvd+rw-mediainfo`), `lsdvd`, `lsblk`, `blkid`, `dd`, `sha256sum`, `isoinfo` (cdrtools / genisoimage).
- Blu-ray title and disc-info utilities `bd_info`, `bd_list_titles` (VideoLAN): https://www.videolan.org/
- scrcpy 5.0.1 and Android `adb logcat`: https://github.com/Genymobile/scrcpy
- Windows `pktmon`, PowerShell; Chromium 157 and Chrome 158 (console and version pages); `curl`.
- ffmpeg (frames and silence measurements from recordings): https://ffmpeg.org/
- Laserweb (the petitioner's own browser player and its daemon, public): https://github.com/jaydens-tasty-slop/laserweb
