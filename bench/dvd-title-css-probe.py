#!/usr/bin/env python3
"""List a DVD-Video disc's titles and running times, and test each title for CSS, without decrypting anything.

  python3 dvd-title-css-probe.py /dev/sgN [chunks_per_title]

Linux only (SG_IO). Needs read/write access to the drive's SCSI generic node (/dev/sgN) and `isoinfo`.

  1. INQUIRY: drive vendor, model, firmware. Refuses anything that is not a CD/DVD drive.
  2. READ DVD STRUCTURE, format 01h (copyright information): CPST (0 = none, 1 = CSS/CPPM) and region mask.
  3. `isoinfo -l` on the drive's block device: where VIDEO_TS.IFO, VTS_nn_0.IFO and the .VOB files sit.
  4. READ(10) of the IFO files, which are never scrambled: the title table (VMG TT_SRPT) and each title's
     first program chain, whose playback time is the title's length.
  5. For each title set: evenly spaced 16-sector READ(10) requests across its VTS_nn_1..9.VOB files,
     unauthenticated. Counts chunks the drive returns and chunks it refuses with ILLEGAL REQUEST,
     ASC/ASCQ 6F/03 ("read of scrambled sector without authentication", MMC).

It never authenticates to the drive, requests a key or decrypts anything; it issues only INQUIRY,
READ DVD STRUCTURE and READ(10). Data read is discarded; nothing from the disc is written anywhere.

IFO layout (DVD-Video): VMG 0xC4 -> TT_SRPT (title count at 0, 12-byte entries from 0x08: angles @1,
chapters @2, VTSN @6, VTS_TTN @7). VTS 0xC8 -> VTS_PTT_SRPT, 0xCC -> VTS_PGCI. PGC +0x02 programs, +0x03
cells, +0x04 BCD playback time hh mm ss ff (ff bits 7-6: 01 = 25 fps, 11 = 30 fps). Table pointers are
sector offsets from the IFO's first sector; each table's end address is at byte 4.
"""
import collections, ctypes, fcntl, json, os, re, shutil, subprocess, sys

SG_IO = 0x2285
SG_DXFER_NONE, SG_DXFER_FROM_DEV = -1, -3
SECTOR = 2048

class SgIoHdr(ctypes.Structure):
    _fields_ = [("interface_id", ctypes.c_int), ("dxfer_direction", ctypes.c_int),
        ("cmd_len", ctypes.c_ubyte), ("mx_sb_len", ctypes.c_ubyte),
        ("iovec_count", ctypes.c_ushort), ("dxfer_len", ctypes.c_uint),
        ("dxferp", ctypes.c_void_p), ("cmdp", ctypes.c_void_p), ("sbp", ctypes.c_void_p),
        ("timeout", ctypes.c_uint), ("flags", ctypes.c_uint), ("pack_id", ctypes.c_int),
        ("usr_ptr", ctypes.c_void_p), ("status", ctypes.c_ubyte),
        ("masked_status", ctypes.c_ubyte), ("msg_status", ctypes.c_ubyte),
        ("sb_len_wr", ctypes.c_ubyte), ("host_status", ctypes.c_ushort),
        ("driver_status", ctypes.c_ushort), ("resid", ctypes.c_int),
        ("duration", ctypes.c_uint), ("info", ctypes.c_uint)]

def sense_parts(sb):
    if not sb: return 0, 0, 0
    rc = sb[0] & 0x7F
    if rc in (0x70, 0x71) and len(sb) >= 14: return sb[2] & 0xF, sb[12], sb[13]
    if rc in (0x72, 0x73) and len(sb) >= 4: return sb[1] & 0xF, sb[2], sb[3]
    return 0, 0, 0

def sg_cmd(fd, cdb, dlen, timeout_ms=30000):
    """One SCSI command in, data from the device. -> (ok, data or None, (key, asc, ascq), transport error)."""
    cdb_b = (ctypes.c_ubyte * len(cdb))(*cdb)
    buf = ctypes.create_string_buffer(max(dlen, 1))
    sense = (ctypes.c_ubyte * 64)()
    h = SgIoHdr(interface_id=ord("S"), dxfer_direction=SG_DXFER_FROM_DEV if dlen else SG_DXFER_NONE,
                cmd_len=len(cdb), mx_sb_len=64, dxfer_len=dlen,
                dxferp=ctypes.cast(buf, ctypes.c_void_p).value,
                cmdp=ctypes.cast(cdb_b, ctypes.c_void_p).value,
                sbp=ctypes.cast(sense, ctypes.c_void_p).value, timeout=timeout_ms)
    try:
        fcntl.ioctl(fd, SG_IO, h)
    except OSError as e:
        return False, None, (0, 0, 0), "ioctl: %s" % e
    if h.host_status or (h.driver_status & 0x7 and h.driver_status & 0x7 != 0x8 and not h.sb_len_wr):
        return False, None, (0, 0, 0), "transport host=%#x driver=%#x" % (h.host_status, h.driver_status)
    if h.status == 0:
        return True, buf.raw[:dlen], (0, 0, 0), None
    return False, None, sense_parts(bytes(sense[:h.sb_len_wr])), None

def read10(fd, lba, n):
    return sg_cmd(fd, [0x28, 0, *lba.to_bytes(4, "big"), 0, *n.to_bytes(2, "big"), 0], n * SECTOR)

def read(fd, lba, n):
    """READ(10) of unscrambled sectors (IFO tables), tried 3 times."""
    for _ in range(3):
        ok, d, s, t = read10(fd, lba, n)
        if ok: return d
    raise SystemExit("read of %d sector(s) at LBA %d failed: sense %s %s" % (n, lba, s, t or ""))

def u16(b, o): return int.from_bytes(b[o:o + 2], "big")
def u32(b, o): return int.from_bytes(b[o:o + 4], "big")
def bcd(x): return (x >> 4) * 10 + (x & 0xF)

def table(fd, base, ptr, maxsec=64):
    first = read(fd, base + ptr, 1)
    n = min((u32(first, 4) + SECTOR) // SECTOR, maxsec)
    return read(fd, base + ptr, n) if n > 1 else first

def pgc_time(p):
    t = p[4:8]
    fps = {1: 25, 3: 30}.get(t[3] >> 6, 30)
    secs = bcd(t[0]) * 3600 + bcd(t[1]) * 60 + bcd(t[2]) + bcd(t[3] & 0x3F) / fps
    return secs, "%d:%02d:%02d" % (bcd(t[0]), bcd(t[1]), bcd(t[2])), fps

def file_map(dev):
    """[(start_lba, end_lba, path)] from `isoinfo -l` (directory metadata only)."""
    try:
        node = "/dev/" + os.listdir("/sys/class/scsi_generic/%s/device/block" % os.path.basename(dev))[0]
    except OSError:
        raise SystemExit("no block device for %s" % dev)
    if not shutil.which("isoinfo"): raise SystemExit("isoinfo not found (cdrtools / genisoimage)")
    out = subprocess.run(["isoinfo", "-l", "-i", node], capture_output=True, text=True, timeout=60).stdout
    files, cur = [], ""
    for line in out.splitlines():
        m = re.match(r"^Directory listing of (.*)", line)
        if m: cur = m.group(1); continue
        m = re.match(r"^-\S+\s+\d+\s+\d+\s+\d+\s+(\d+)\s+\w+\s+\d+\s+\d+\s+\[\s*(\d+)[^\]]*\]\s+(.+)$", line)
        if m:
            size, ext, name = int(m.group(1)), int(m.group(2)), m.group(3).split(";")[0]
            files.append((ext, ext + max((size + SECTOR - 1) // SECTOR, 1) - 1, cur + name))
    return sorted(files)

def probe(fd, lo, hi, k):
    """k evenly spaced 16-sector unauthenticated reads across lo..hi."""
    res = collections.Counter()
    for i in range(k):
        ok, d, s, t = read10(fd, lo + (hi - 15 - lo) * i // max(k - 1, 1), 16)
        if ok: res["read"] += 1
        elif t: res["transport-error"] += 1
        elif s[0] == 5 and s[1] == 0x6F and s[2] == 0x03: res["refused-scrambled-6F/03"] += 1
        elif s[0] == 3: res["medium-error"] += 1
        else: res["other-%02X/%02X/%02X" % s] += 1
    return dict(res)

def main():
    if len(sys.argv) < 2: raise SystemExit(__doc__)
    dev, k = sys.argv[1], int(sys.argv[2]) if len(sys.argv) > 2 else 64
    fd = os.open(dev, os.O_RDWR | os.O_NONBLOCK)
    ok, inq, s, t = sg_cmd(fd, [0x12, 0, 0, 0, 96, 0], 96, 5000)
    if not ok: raise SystemExit("INQUIRY failed: %s %s" % (s, t))
    if inq[0] & 0x1F != 5: raise SystemExit("refusing: %s is not a CD/DVD drive" % dev)
    drive = {"device": dev, "vendor": inq[8:16].decode().strip(), "product": inq[16:32].decode().strip(),
             "firmware": inq[32:36].decode().strip()}
    ok, d, s, t = sg_cmd(fd, [0xAD, 0, 0, 0, 0, 0, 0, 0x01, 0, 8, 0, 0], 8, 10000)
    if not ok: raise SystemExit("READ DVD STRUCTURE (copyright) failed: %s %s" % (s, t))
    copyright = {"bytes": d.hex(), "CPST": d[4],
                 "CPST_meaning": {0: "no copy protection", 1: "CSS/CPPM"}.get(d[4], "other"),
                 "region_mask": "%02x" % d[5], "regions_playable": [r + 1 for r in range(8) if not (d[5] >> r) & 1]}
    files = file_map(dev)
    by = {n.upper(): a for a, b, n in files}
    pvd = read(fd, 16, 1)
    label = pvd[40:72].decode("latin-1").strip() if pvd[1:6] == b"CD001" else None
    vmg = by["/VIDEO_TS/VIDEO_TS.IFO"]
    hdr = read(fd, vmg, 1)
    if hdr[:12] != b"DVDVIDEO-VMG": raise SystemExit("VIDEO_TS.IFO has no DVDVIDEO-VMG header")
    tt = table(fd, vmg, u32(hdr, 0xC4))
    vts_cache, titles = {}, []
    for i in range(u16(tt, 0)):
        e = tt[8 + 12 * i: 20 + 12 * i]
        chapters, vtsn, ttn = u16(e, 2), e[6], e[7]
        if vtsn not in vts_cache:
            base = by["/VIDEO_TS/VTS_%02d_0.IFO" % vtsn]
            vh = read(fd, base, 1)
            if vh[:12] != b"DVDVIDEO-VTS": raise SystemExit("VTS_%02d_0.IFO has no DVDVIDEO-VTS header" % vtsn)
            vts_cache[vtsn] = (table(fd, base, u32(vh, 0xC8)), table(fd, base, u32(vh, 0xCC)))
        ptt, pgci = vts_cache[vtsn]
        pgcn = u16(ptt, u32(ptt, 8 + 4 * (ttn - 1)))
        pgc = pgci[u32(pgci, 8 + 8 * (pgcn - 1) + 4):]
        secs, hms, fps = pgc_time(pgc)
        titles.append({"title": i + 1, "title_set": "VTS_%02d" % vtsn, "length": hms, "minutes": round(secs / 60, 1),
                       "chapters": chapters, "frame_rate": fps})
    sets = collections.defaultdict(list)
    for a, b, n in files:
        m = re.search(r"VTS_(\d\d)_[1-9]\.VOB$", n.upper())
        if m: sets["VTS_%s" % m.group(1)].append((a, b))
    probes = {}
    for vts in sorted(sets):
        lo, hi = min(a for a, b in sets[vts]), max(b for a, b in sets[vts])
        probes[vts] = {"vob_lba_range": [lo, hi], "chunks": k, "results": probe(fd, lo, hi, k)}
    for t in titles:
        t["probe"] = probes.get(t["title_set"], {}).get("results")
    print(json.dumps({"drive": drive, "copyright_descriptor": copyright, "volume_label": label,
                      "titles": titles, "title_set_probes": probes}, indent=1))

if __name__ == "__main__":
    main()
