"""Parse AACS metadata and test stream encryption on a mounted Blu-ray. Reads into memory only; writes nothing."""
import hashlib, os, sys
M = sys.argv[1]
A = os.path.join(M, 'AACS')
print('AACS directory entries:', sorted(os.listdir(A)))
for name in sorted(os.listdir(A)):
    p = os.path.join(A, name)
    if os.path.isfile(p):
        b = open(p, 'rb').read()
        print(f'{name}\t{len(b)} bytes\tsha256 {hashlib.sha256(b).hexdigest()}')
for cer in ('Content000.cer', 'Content001.cer'):
    b = open(os.path.join(A, cer), 'rb').read()
    print(f'\n{cer}: certificate type 0x{b[0]:02x}; byte1 0x{b[1]:02x} -> bus encryption enabled flag (bit 7) = {b[1] >> 7}; '
          f'format version 0x{int.from_bytes(b[2:4], "big"):04x}')
mkb = open(os.path.join(A, 'MKB_RO.inf'), 'rb').read()
rt, rl = mkb[0], int.from_bytes(mkb[1:4], 'big')
print(f'\nMKB_RO.inf first record: type 0x{rt:02x}, length {rl}; MKB type 0x{int.from_bytes(mkb[4:8], "big"):08x}, '
      f'version {int.from_bytes(mkb[8:12], "big")}')
vol = [n for n in os.listdir(A) if 'vol' in n.lower()]
print('files under AACS/ whose name contains "vol":', vol or 'none')

# Stream test: BD source packets are 192 bytes (4-byte TP_extra_header + 188-byte TS packet, sync 0x47).
# AACS encrypts each 6144-byte aligned unit (32 packets) except its first 16 bytes.
def test(path, frac, units=512):
    size = os.path.getsize(path)
    off = (int(size * frac) // 6144) * 6144
    with open(path, 'rb') as f:
        f.seek(off); data = f.read(units * 6144)
    n = len(data) // 192
    sync = [i for i in range(n) if data[i * 192 + 4] == 0x47]
    first = sum(1 for i in sync if i % 32 == 0)
    cpi = sorted({data[u * 6144] >> 6 for u in range(len(data) // 6144)})
    print(f'{os.path.basename(path)} @ {frac:.0%} (offset {off}): {n} packets, {len(sync)} with 0x47 at byte 4 '
          f'({first} of them are the first packet of a 6144-byte unit; {len(data)//6144} units); '
          f'copy_permission_indicator values in unit headers: {cpi}')
S = os.path.join(M, 'BDMV', 'STREAM')
main = max((os.path.join(S, n) for n in os.listdir(S)), key=os.path.getsize)
print()
for fr in (0.0, 0.25, 0.5, 0.75, 0.99):
    test(main, fr)
