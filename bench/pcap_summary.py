# Summarize a pcapng: DNS answers for names matching a pattern, TCP flows to
# those IPs (SYN/SYN-ACK/RST/FIN, bytes each way), and TLS ClientHello SNI.
import sys, struct, re, collections, socket
path, pat = sys.argv[1], re.compile(sys.argv[2], re.I)
f = open(path, 'rb'); data = f.read()
pos = 0; ifs = []; pkts = []
while pos + 12 <= len(data):
    btype, blen = struct.unpack_from('<II', data, pos)
    if blen < 12: break
    body = data[pos+8:pos+blen-4]
    if btype == 0x00000001:  # IDB
        linktype = struct.unpack_from('<H', body, 0)[0]; tsres = 6
        o = 8
        while o + 4 <= len(body):
            code, ln = struct.unpack_from('<HH', body, o)
            if code == 0: break
            if code == 9: tsres = body[o+4]
            o += 4 + ((ln + 3) & ~3)
        ifs.append((linktype, tsres))
    elif btype == 0x00000006:  # EPB
        iface, th, tl, caplen, origlen = struct.unpack_from('<IIIII', body, 0)
        ts = (th << 32) | tl
        lt, res = ifs[iface] if iface < len(ifs) else (1, 6)
        div = 10 ** res if res < 128 else 2 ** (res & 0x7f)
        pkts.append((ts / div, lt, body[20:20+caplen]))
    pos += blen
def ip_payload(lt, p):
    if lt == 1:
        if len(p) < 14: return None
        et = struct.unpack_from('!H', p, 12)[0]; o = 14
        if et == 0x8100: et = struct.unpack_from('!H', p, 16)[0]; o = 18
        if et not in (0x0800, 0x86DD): return None
        p = p[o:]
    elif lt not in (101, 228, 229): return None
    if len(p) >= 20 and p[0] >> 4 == 4:
        ihl = (p[0] & 15) * 4
        return p[9], socket.inet_ntoa(p[12:16]), socket.inet_ntoa(p[16:20]), p[ihl:]
    if len(p) >= 40 and p[0] >> 4 == 6:
        return p[6], socket.inet_ntop(socket.AF_INET6, p[8:24]), socket.inet_ntop(socket.AF_INET6, p[24:40]), p[40:]
    return None
import datetime
def t(ts): return datetime.datetime.fromtimestamp(ts, datetime.UTC).strftime('%H:%M:%S.%fZ')[:-4]
def dns_names(m, o):
    labels = []; jumped = False; end = None; n = 0
    while n < 50:
        n += 1
        if o >= len(m): break
        l = m[o]
        if l == 0: o += 1; break
        if l & 0xC0 == 0xC0:
            if end is None: end = o + 2
            o = ((l & 0x3F) << 8) | m[o+1]; continue
        labels.append(m[o+1:o+1+l].decode('ascii', 'replace')); o += 1 + l
    return '.'.join(labels), (end if end is not None else o)
watch_ips = set(); seen = set()
dns_lines = []; flows = collections.OrderedDict(); sni = []
for ts, lt, p in pkts:
    r = ip_payload(lt, p)
    if not r: continue
    proto, src, dst, seg = r
    if proto == 17 and len(seg) >= 8:
        sp, dp = struct.unpack_from('!HH', seg, 0); m = seg[8:]
        if 53 in (sp, dp) and len(m) >= 12:
            qd, an = struct.unpack_from('!HH', m, 4); flags = struct.unpack_from('!H', m, 2)[0]
            o = 12; qname, o = dns_names(m, o); qtype = struct.unpack_from('!H', m, o)[0] if o + 2 <= len(m) else 0; o += 4
            if not pat.search(qname): continue
            if not flags & 0x8000:
                key = ('q', qname, qtype, round(ts, 1))
                if key not in seen: seen.add(key); dns_lines.append(f'{t(ts)} query {qname} type {qtype} {src}->{dst}')
                continue
            rcode = flags & 15; answers = []
            for _ in range(an):
                nm, o = dns_names(m, o)
                if o + 10 > len(m): break
                atype, _, _, rdl = struct.unpack_from('!HHIH', m, o); o += 10; rd = m[o:o+rdl]; o += rdl
                if atype == 1 and rdl == 4: a = socket.inet_ntoa(rd); answers.append(a); watch_ips.add(a)
                elif atype == 28 and rdl == 16: a = socket.inet_ntop(socket.AF_INET6, rd); answers.append(a); watch_ips.add(a)
                elif atype == 5: answers.append('CNAME ' + dns_names(m, o - rdl)[0])
            key = ('r', qname, qtype, rcode, tuple(answers))
            if key not in seen: seen.add(key); dns_lines.append(f'{t(ts)} answer {qname} type {qtype} rcode {rcode} -> {", ".join(answers) or "(none)"}')
    elif proto == 6 and len(seg) >= 20:
        sp, dp = struct.unpack_from('!HH', seg, 0); off = (seg[12] >> 4) * 4; fl = seg[13]; pl = seg[off:]
        if (dst, dp, src, sp) in flows: k = (dst, dp, src, sp); d = 'in'
        elif src.startswith(('10.', 'fe80', '192.168.')) or (src, sp, dst, dp) in flows: k = (src, sp, dst, dp); d = 'out'
        else: k = (dst, dp, src, sp); d = 'in'
        fl_ = flows.setdefault(k, {'first': ts, 'last': ts, 'out': 0, 'in': 0, 'flags': [], 'sni': None})
        fl_['last'] = ts; fl_[d] += len(pl)
        names = [n for b, n in ((2, 'SYN'), (16, 'ACK'), (4, 'RST'), (1, 'FIN')) if fl & b]
        tag = d + ':' + '+'.join(n for n in names if n != 'ACK' or fl & 2)
        if (fl & 0x07) and len(fl_['flags']) < 12: fl_['flags'].append(f'{t(ts)} {tag}')
        if d == 'out' and len(pl) > 43 and pl[0] == 0x16 and pl[5] == 1:
            try:
                o = 43; sl = pl[o]; o += 1 + sl; cl = struct.unpack_from('!H', pl, o)[0]; o += 2 + cl; o += 1 + pl[o]
                el = struct.unpack_from('!H', pl, o)[0]; o += 2; end = o + el
                while o + 4 <= end:
                    et, ln = struct.unpack_from('!HH', pl, o); o += 4
                    if et == 0: fl_['sni'] = pl[o+5:o+5+struct.unpack_from('!H', pl, o+3)[0]].decode('ascii', 'replace')
                    o += ln
            except Exception: pass
print(f'packets: {len(pkts)}  first {t(pkts[0][0])}  last {t(pkts[-1][0])}')
print('--- DNS (matching names)'); print('\n'.join(dns_lines))
print('--- TCP flows to answered IPs, or TLS ClientHellos whose SNI matches')
for k, v in flows.items():
    if not (k[2] in watch_ips or (v['sni'] and pat.search(v['sni']))): continue
    print(f'{k[0]}:{k[1]} -> {k[2]}:{k[3]}  {t(v["first"])}..{t(v["last"])}  bytes out {v["out"]} in {v["in"]}  SNI {v["sni"]}')
    for x in v['flags']: print('     ', x)
