"""Stream test on a mounted Blu-ray (any disc): 0x47 sync at byte 4 of each 192-byte source packet,
and copy_permission_indicator in each 6144-byte unit header. Reads into memory only."""
import os, sys
M = sys.argv[1]
print('AACS directory present:', os.path.isdir(os.path.join(M, 'AACS')))
S = os.path.join(M, 'BDMV', 'STREAM')
main = max((os.path.join(S, n) for n in os.listdir(S)), key=os.path.getsize)
print('largest stream:', os.path.basename(main), os.path.getsize(main), 'bytes')
for frac in (0.0, 0.25, 0.5, 0.75, 0.99):
    size = os.path.getsize(main); off = (int(size * frac) // 6144) * 6144
    with open(main, 'rb') as f:
        f.seek(off); data = f.read(512 * 6144)
    n = len(data) // 192
    sync = [i for i in range(n) if data[i * 192 + 4] == 0x47]
    first = sum(1 for i in sync if i % 32 == 0)
    cpi = sorted({data[u * 6144] >> 6 for u in range(len(data) // 6144)})
    print(f'{os.path.basename(main)} @ {frac:.0%} (offset {off}): {n} packets, {len(sync)} with 0x47 at byte 4 '
          f'({first} of them are the first packet of a 6144-byte unit; {len(data)//6144} units); '
          f'copy_permission_indicator values in unit headers: {cpi}')
