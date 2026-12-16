"""Reference BC6H decoder for the known-answer tests, written from the Direct3D 11.3 functional spec.

It shares only the bit-scatter and partition tables with src/image/blockdecode.bc6h.swg (they are
read from that file); the endpoint arithmetic is independent. For the unsigned format its output
rounded to 8 bits agrees with Pillow's decoder on every texel of thousands of random blocks of all
fourteen modes; for the signed format Pillow disagrees on under 0.5 percent of texels, all of them
cases where it returns saturated values for small positive results.
"""
import re
import numpy as np
from pathlib import Path

SRC = Path(__file__).resolve().parents[3] / 'src' / 'image'
t6 = (SRC / 'blockdecode.bc6h.swg').read_text()
t7 = (SRC / 'blockdecode.bc7.swg').read_text()


def table(text, name):
    body = re.search('const ' + name + r': \[[^=]*= \[(.*?)\n\]', text, re.S).group(1)
    return [int(x, 0) for x in re.findall(r'0x[0-9a-fA-F]+|\d+', body)]
FIELDS = [list(map(int, r)) for r in np.array(table(t6, "Bc6hFields")).reshape(32, -1)]
MODES = [list(map(int, r)) for r in np.array(table(t6, "Bc6hModes")).reshape(32, 6)]
P2 = table(t7, 'Bc7Partition2'); A2 = table(t7, 'Bc7Anchor2')
W3 = [0, 9, 18, 27, 37, 46, 55, 64]; W4 = [0, 4, 9, 13, 17, 21, 26, 30, 34, 38, 43, 47, 51, 55, 60, 64]

def bits(block, pos, n):
    v = int.from_bytes(block, 'little')
    return (v >> pos) & ((1 << n) - 1)
def sx(v, n):
    v &= (1 << n) - 1
    return v - (1 << n) if v >> (n - 1) else v

def decode(block, signed):
    mode = bits(block, 0, 2); pos = 2
    if mode & 2:
        mode |= bits(block, 2, 3) << 2; pos = 5
    tr, part, eb, dr, dg, db = MODES[mode]
    if eb == 0:
        return None
    w = [0] * 12
    for e in FIELDS[mode]:
        if e == 0: break
        c, s, tg = e >> 10, (e >> 4) & 63, e & 15
        w[tg] |= bits(block, pos, c) << s; pos += c
    ns = 2 if part else 1
    ep = [[0] * 4 for _ in range(3)]
    for ch, db_ in enumerate((dr, dg, db)):
        base = sx(w[ch * 4], eb) if signed else w[ch * 4]
        ep[ch][0] = base
        for s in range(1, ns * 2):
            v = w[ch * 4 + s]
            if signed or tr: v = sx(v, db_)
            if tr:
                v = (v + base) & ((1 << eb) - 1)
                if signed: v = sx(v, eb)
            ep[ch][s] = v
        for s in range(ns * 2):
            v = ep[ch][s]
            if signed:
                if eb < 16:
                    neg = v < 0; a = -v if neg else v
                    if a == 0: u = 0
                    elif a >= (1 << (eb - 1)) - 1: u = 0x7FFF
                    else: u = ((a << 15) + 0x4000) >> (eb - 1)
                    v = -u if neg else u
            else:
                if eb < 15:
                    if v == 0: pass
                    elif v == (1 << eb) - 1: v = 0xFFFF
                    else: v = ((v << 15) + 0x4000) >> (eb - 1)
            ep[ch][s] = v
    pi = 0; ib = 4
    if part:
        pi = bits(block, pos, 5); pos += 5; ib = 3
    out = []
    for i in range(16):
        sub = (P2[pi] >> i) & 1 if part else 0
        anc = A2[pi] if (part and sub) else 0
        n = ib - 1 if i == anc else ib
        idx = bits(block, pos, n); pos += n
        wt = (W3 if ib == 3 else W4)[idx]
        px = []
        for ch in range(3):
            v = (ep[ch][sub * 2] * (64 - wt) + ep[ch][sub * 2 + 1] * wt + 32) >> 6
            if signed:
                h = (((-v) * 31) >> 5) | 0x8000 if v < 0 else (v * 31) >> 5
            else:
                h = (v * 31) >> 6
            px.append(h)
        out.append(px)
    return out

def half(h):
    return float(np.array([h], dtype=np.uint16).view(np.float16)[0])
