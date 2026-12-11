#!/usr/bin/env python3
import argparse

def e5(v): return (v << 3) | (v >> 2)
def e6(v): return (v << 2) | (v >> 4)
def bl(a, b, w): return (a * (4 - w) + b * w + 2) >> 2

def blend_pix(a, b, w):
    r = bl(e5((a >> 11) & 31), e5((b >> 11) & 31), w)
    g = bl(e6((a >> 5) & 63),  e6((b >> 5) & 63),  w)
    blu = bl(e5(a & 31),       e5(b & 31),         w)
    return ((r >> 3) << 11) | ((g >> 2) << 5) | (blu >> 3)

def gen(in_w, in_h):
    m = []
    for y in range(in_h):
        for x in range(in_w):
            r = (x * 3 + y * 5) & 31
            g = (x * 7 + y * 3) & 63
            b = (x * 5 + y * 11) & 31
            m.append((r << 11) | (g << 5) | b)
    return m

def scale(src, in_w, in_h, out_w, out_h):
    dst = []
    for oy in range(out_h):
        sy = oy * 5
        y0, wy = sy >> 2, sy & 3
        y1 = min(y0 + 1, in_h - 1)
        for ox in range(out_w):
            sx = ox * 5
            x0, wx = sx >> 2, sx & 3
            x1 = min(x0 + 1, in_w - 1)
            p00 = src[y0 * in_w + x0]; p01 = src[y0 * in_w + x1]
            p10 = src[y1 * in_w + x0]; p11 = src[y1 * in_w + x1]
            h0 = blend_pix(p00, p01, wx)
            h1 = blend_pix(p10, p11, wx)
            dst.append(blend_pix(h0, h1, wy))
    return dst

ap = argparse.ArgumentParser()
ap.add_argument('--in_w', type=int, default=1280)
ap.add_argument('--in_h', type=int, default=720)
ap.add_argument('--out_w', type=int, default=1024)
ap.add_argument('--out_h', type=int, default=576)
a = ap.parse_args()
src = gen(a.in_w, a.in_h)
dst = scale(src, a.in_w, a.in_h, a.out_w, a.out_h)
with open('scale_in.hex', 'w') as f:
    for v in src: f.write(f'{v:04x}\n')
with open('scale_golden.hex', 'w') as f:
    for v in dst: f.write(f'{v:04x}\n')
print(f'IN={len(src)} OUT={len(dst)} expect={a.out_w*a.out_h}')
