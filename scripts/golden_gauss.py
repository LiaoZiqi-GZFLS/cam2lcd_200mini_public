#!/usr/bin/env python3
# 64x48 RGB565 input (expanded to RGB888 by the DUT), 3x3 Gaussian
# [1 2 1;2 4 2;1 2 1]/16, edge replication, one-line delayed output.
W, H = 64, 48
K = [[1,2,1],[2,4,2],[1,2,1]]

def clamp(v): return 0 if v < 0 else (255 if v > 255 else v)

def gen():
    img = []
    for y in range(H):
        for x in range(W):
            r = (x * 4 + y * 3) & 255
            g = (x * 2 + y * 7) & 255
            b = (x * 9 + y * 5) & 255
            if (x == 20 and y == 15): r, g, b = 255, 255, 255
            if (x == 40 and y == 30): r, g, b = 0, 0, 0
            img.append((r << 16) | (g << 8) | b)
    return img

def gauss(img):
    out = []
    for y in range(H):
        for x in range(W):
            acc = [0, 0, 0]
            for ky in range(3):
                yy = min(max(y + ky - 1, 0), H - 1)
                for kx in range(3):
                    xx = min(max(x + kx - 1, 0), W - 1)
                    p = img[yy * W + xx]
                    w = K[ky][kx]
                    acc[0] += ((p >> 16) & 255) * w
                    acc[1] += ((p >> 8) & 255) * w
                    acc[2] += (p & 255) * w
            r = clamp((acc[0] + 8) >> 4)
            g = clamp((acc[1] + 8) >> 4)
            b = clamp((acc[2] + 8) >> 4)
            out.append((r << 16) | (g << 8) | b)
    return out

def to565(v):
    r, g, b = (v >> 16) & 255, (v >> 8) & 255, v & 255
    return ((r >> 3) << 11) | ((g >> 2) << 5) | (b >> 3)

def exp565(p):
    r5, g6, b5 = (p >> 11) & 31, (p >> 5) & 63, p & 31
    r8 = (r5 << 3) | (r5 >> 2)
    g8 = (g6 << 2) | (g6 >> 4)
    b8 = (b5 << 3) | (b5 >> 2)
    return (r8 << 16) | (g8 << 8) | b8

# The DUT buffers RGB565 (PDS's 16-bit distributed-RAM cap) and expands to
# RGB888 before the convolution, so the golden runs on the expanded image.
src565 = [to565(v) for v in gen()]
img888 = [exp565(p) for p in src565]
dst = gauss(img888)
with open('gauss_in.hex', 'w') as f:
    for v in src565: f.write('%04x\n' % v)
with open('gauss_golden.hex', 'w') as f:
    for v in dst: f.write('%06x\n' % v)
print('IN=%d OUT=%d' % (len(src565), len(dst)))
