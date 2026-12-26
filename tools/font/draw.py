# -*- coding: utf-8 -*-
import numpy as np, cv2
cv2.setNumThreads(1)
Q = 0.5            # 画素 / 単位
OV = 4             # 上塗りの細かさ
M = 200            # まわりの余白(単位)

def spline(pts, closed=False, step=6.0):
    """点をなめらかに通る線(centripetal Catmull-Rom)を細かい点にする"""
    p = np.array(pts, float)
    if len(p) == 1:
        return p
    if closed:
        ext = np.vstack([p[-1], p, p[0], p[1]])
        n = len(p)
    else:
        a = 2 * p[0] - p[1]; b = 2 * p[-1] - p[-2]
        if len(p) > 2:      # 端の曲がりは、となりの曲がりの 1/4 だけ引きつぐ
            a = a + 0.25 * ((p[2] - p[1]) - (p[1] - p[0])) * min(1.0, np.hypot(*(p[1] - p[0])) / max(np.hypot(*(p[2] - p[1])), 1))
            b = b + 0.25 * ((p[-3] - p[-2]) - (p[-2] - p[-1])) * min(1.0, np.hypot(*(p[-1] - p[-2])) / max(np.hypot(*(p[-3] - p[-2])), 1))
        ext = np.vstack([a, p, b]); n = len(p) - 1
    out = []
    for i in range(n):
        P0, P1, P2, P3 = ext[i], ext[i + 1], ext[i + 2], ext[i + 3]
        t0 = 0.0
        t1 = t0 + max(np.hypot(*(P1 - P0)), 1e-3) ** 0.5
        t2 = t1 + max(np.hypot(*(P2 - P1)), 1e-3) ** 0.5
        t3 = t2 + max(np.hypot(*(P3 - P2)), 1e-3) ** 0.5
        k = max(2, int(np.hypot(*(P2 - P1)) / step) + 1)
        t = np.linspace(t1, t2, k, endpoint=False)[:, None]
        A1 = (t1 - t) / (t1 - t0) * P0 + (t - t0) / (t1 - t0) * P1
        A2 = (t2 - t) / (t2 - t1) * P1 + (t - t1) / (t2 - t1) * P2
        A3 = (t3 - t) / (t3 - t2) * P2 + (t - t2) / (t3 - t2) * P3
        B1 = (t2 - t) / (t2 - t0) * A1 + (t - t0) / (t2 - t0) * A2
        B2 = (t3 - t) / (t3 - t1) * A2 + (t - t1) / (t3 - t1) * A3
        out.append((t2 - t) / (t2 - t1) * B1 + (t - t1) / (t2 - t1) * B2)
    if not closed:
        out.append(p[-1:])
    return np.vstack(out)

def parse(s):
    mult, closed = 1.0, False
    parts = s.split()
    pts = []
    for q in parts:
        if q.startswith("*"): mult = float(q[1:])
        elif q == "@": closed = True
        else:
            v = [float(x) for x in q.split(",")]
            pts.append((v[0], v[1], v[2] if len(v) > 2 else 1.0))
    return mult, closed, pts

BULGE, WAIST = 0.07, 0.04

def brush(path, r, closed, bulge=None, waist=None, free=(True, True)):
    """線に沿った半径。離れた端は少しふくらみ、真ん中は少し細い(マシュマロの形)。ほかの線につながる端はふくらませない"""
    bulge = BULGE if bulge is None else bulge; waist = WAIST if waist is None else waist
    n = len(path)
    if n == 1:
        return np.array([r * (1 + bulge)])
    seg = np.hypot(*np.diff(path, axis=0).T)
    L = np.concatenate([[0], np.cumsum(seg)])
    if closed:
        return np.full(n, r)
    ka = np.exp(-(L / (1.5 * r)) ** 2) * (bulge + waist if free[0] else waist)
    kb = np.exp(-((L[-1] - L) / (1.5 * r)) ** 2) * (bulge + waist if free[1] else waist)
    return r * (1 - waist + np.maximum(ka, kb))

class Canvas:
    def __init__(self, w=1000, h=1000):
        self.w, self.h = w, h
        self.W = int((w + 2 * M) * Q); self.H = int((h + 2 * M) * Q)

    def blank(self):
        return np.zeros((self.H * OV, self.W * OV), np.uint8)

    def stroke(self, img, path, rad):
        k = Q * OV * 16
        for (x, y), r in zip(path, rad):
            cv2.circle(img, (int(round((x + M) * k)), int(round((y + M) * k))), int(round(r * k)), 1, -1, cv2.LINE_8, 4)
        return img

    def down(self, img):
        return cv2.resize(img.astype(np.float32), (self.W, self.H), interpolation=cv2.INTER_AREA)

def paint(glyph, canvas, wmul=1.0, tf=None):
    width, strokes = glyph
    img = canvas.blank()
    lines = []
    for st in strokes:
        mult, closed, pts = parse(st)
        p = np.array(pts, float)
        w = p[:, 2]; p = p[:, :2]
        if tf is not None: p = tf(p)
        lines.append((spline(p, closed), p, w, width * mult * wmul / 2, closed))
    for i, (path, p, w, r, closed) in enumerate(lines):
        free = [True, True]
        for j, other in enumerate(lines):
            if i == j: continue
            for k, e in ((0, path[0]), (1, path[-1])):
                if np.hypot(*(other[0] - e).T).min() < 0.75 * max(r, other[3]): free[k] = False
        rad = brush(path, r, closed, free=free)
        if (w != 1).any():      # 点ごとの倍率を、線に沿ってなめらかに
            near = np.array([np.argmin(np.hypot(*(path - q).T)) for q in p])
            order = np.maximum.accumulate(near)
            rad = rad * np.interp(np.arange(len(path)), order, w)
        canvas.stroke(img, path, rad)
    return canvas.down(img)


def draw(glyph, canvas, wmul=1.0, tf=None, gap=46, thin=0.6):
    """線を描き、細く描いたときに開いているすき間が、太さでふさがる所だけ gap 単位あける。
    角の奥が埋まるだけの所(すき間の片側だけが開いている所)は、そのまま埋める"""
    f = paint(glyph, canvas, wmul, tf)
    if not gap: return f
    t = paint(glyph, canvas, wmul * thin, tf)
    m = f > 0.5
    d, ridge = midline(t > 0.5)
    ridge &= d > (gap / 2 + 4) * Q
    # 太い字では、まん中の線のまわりに gap/2 の円が入らない所
    room = cv2.distanceTransform((~m).astype(np.uint8), cv2.DIST_L2, cv2.DIST_MASK_PRECISE)
    bad = ridge & (room < gap / 2 * Q)
    if not bad.any(): return f
    k3 = np.ones((3, 3), np.uint8)
    n, lab, st, _ = cv2.connectedComponentsWithStats(cv2.dilate(bad.astype(np.uint8), k3), connectivity=8)
    good = ridge & ~bad
    keep = np.zeros_like(bad)
    room_id = cv2.connectedComponents((~(t > 0.5)).astype(np.uint8), connectivity=4)[1]     # 細い字の、つながった空き
    left = np.bincount(room_id[~m].ravel(), minlength=int(room_id.max()) + 1)                # そのうち太い字でも空いている広さ
    for i in range(1, n):
        c = lab == i
        near = cv2.dilate(c.astype(np.uint8), np.ones((5, 5), np.uint8)) > 0
        ends = cv2.connectedComponents(cv2.dilate((near & good).astype(np.uint8), k3), connectivity=8)[0] - 1
        part = bad & c
        top = d[part].max()
        if ends == 1 or top < 0.75 * gap * Q: continue      # 角の奥
        if ends == 0:       # 太さで丸ごとふさがる、字の中の小さなすき間。いちばん広い所のまわりだけ残す
            ids = room_id[part]
            if left[np.bincount(ids).argmax()] > 30: continue
            part &= d > 0.72 * top
        else:               # 両側が開いている。近くで空きどうしがつながっているなら、ただの角
            x, y, w, h = st[i, :4]
            y0, y1, x0, x1 = max(0, y - 14), y + h + 14, max(0, x - 14), x + w + 14
            free = cv2.connectedComponents((~m[y0:y1, x0:x1]).astype(np.uint8), connectivity=4)[1]
            touch = set(free[(near & good)[y0:y1, x0:x1]].tolist()) - {0}
            if len(touch) < 2: continue
        keep |= part
    if not keep.any(): return f
    cut = union_of_discs(np.full(d.shape, gap / 2 * Q, np.float32), keep, gap / 2 * Q) > 0
    cut &= ~(t > 0.5)
    return np.where(cut, 0, f).astype(np.float32)


def midline(m, q=Q):
    """字の外側で、2 つの線からの距離が等しい所(すき間の真ん中の線)"""
    d, lab = cv2.distanceTransformWithLabels((~m).astype(np.uint8), cv2.DIST_L2, cv2.DIST_MASK_5, labelType=cv2.DIST_LABEL_PIXEL)
    ys, xs = np.where(m)
    n = int(lab.max()) + 1
    lx = np.zeros(n, np.float32); ly = np.zeros(n, np.float32)
    lx[lab[ys, xs]] = xs; ly[lab[ys, xs]] = ys
    nx, ny = lx[lab], ly[lab]
    ridge = np.zeros(m.shape, bool)
    dm = np.maximum(d, 1)
    for ax in (0, 1):
        a = np.hypot(np.roll(nx, -1, ax) - nx, np.roll(ny, -1, ax) - ny)
        r = (a > 1.6 * dm) & (a > 5.0)
        ridge |= r | np.roll(r, 1, ax)
    ridge &= ~m
    ridge[:2] = ridge[-2:] = False; ridge[:, :2] = ridge[:, -2:] = False
    return d, ridge


def soften(f, sigma):
    return cv2.GaussianBlur(f, (0, 0), sigma * Q)


def grow(f, t, gap, q=Q):
    """線を片側 t 単位まで太らせる。向かい合う線のあいだは gap 単位より狭くしない(先にせまかった所はそのまま)"""
    m = f > 0.5
    d, lab = cv2.distanceTransformWithLabels((~m).astype(np.uint8), cv2.DIST_L2, cv2.DIST_MASK_5, labelType=cv2.DIST_LABEL_PIXEL)
    ys, xs = np.where(m)
    n = int(lab.max()) + 1
    lx = np.zeros(n, np.float32); ly = np.zeros(n, np.float32)
    lx[lab[ys, xs]] = xs; ly[lab[ys, xs]] = ys
    nx, ny = lx[lab], ly[lab]
    ridge = np.zeros(m.shape, bool)
    dm = np.maximum(d, 1)
    for ax in (0, 1):
        a = np.hypot(np.roll(nx, -1, ax) - nx, np.roll(ny, -1, ax) - ny)
        r = (a > 1.6 * dm) & (a > 5.0)
        ridge |= r | np.roll(r, 1, ax)
    ridge &= ~m
    ridge[:2] = ridge[-2:] = False; ridge[:, :2] = ridge[:, -2:] = False
    out = d <= t * q
    if ridge.any():
        # 真ん中の線に沿って、すき間を残す。もともと狭い所(角の奥など)は、元のすき間より広げない
        rad = np.minimum(gap / 2 * q, 0.92 * d)
        out &= ~(union_of_discs(rad, ridge, gap / 2 * q) > 0)
    return (out | m).astype(np.float32)


def union_of_discs(r, keep, rmax):
    """keep の画素を中心にした半径 r の円の和(正 = 中)"""
    h = np.where(keep, r * r, -1e6).astype(np.float32)
    n = int(np.ceil(rmax)) + 1
    for axis in (1, 0):
        g = h.copy()
        for k in range(1, n + 1):
            if axis == 1:
                np.maximum(g[:, k:], h[:, :-k] - k * k, out=g[:, k:])
                np.maximum(g[:, :-k], h[:, k:] - k * k, out=g[:, :-k])
            else:
                np.maximum(g[k:, :], h[:-k, :] - k * k, out=g[k:, :])
                np.maximum(g[:-k, :], h[k:, :] - k * k, out=g[:-k, :])
        h = g
    return h
