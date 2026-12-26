# -*- coding: utf-8 -*-
# 仕上げ: 1) 細くとがったまま残った払いやはねの先を、丸い端に直す 2) 点の数を減らしてファイルを小さくする
import sys, time, pickle, math, numpy as np, cv2
from concurrent.futures import ProcessPoolExecutor
import trace
cv2.setNumThreads(1)
S = 0.5; PAD = 60
RATIO, REACH = 0.56, 90

def curve(c, per=10):
    """制御点だけの 2 次 B スプラインを細かい点に"""
    c = np.asarray(c, float)
    a = (np.roll(c, 1, 0) + c) / 2; b = (c + np.roll(c, -1, 0)) / 2
    t = np.linspace(0, 1, per, endpoint=False)[None, :, None]
    q = (1 - t) ** 2 * a[:, None] + 2 * (1 - t) * t * c[:, None] + t * t * b[:, None]
    return q.reshape(-1, 2)

def fill(cs, over=2):
    pts = [curve(c, 6) for c in cs]
    al = np.vstack(pts); lo = np.floor(al.min(0) - PAD); hi = np.ceil(al.max(0) + PAD)
    w, h = int((hi[0] - lo[0]) * S), int((hi[1] - lo[1]) * S)
    im = np.zeros((h * over, w * over), np.uint8)
    for p, c in zip(pts, cs):       # 穴は偶奇で抜く(重なりは無い)
        m = np.zeros_like(im)
        q = np.stack([(p[:, 0] - lo[0]) * S, (hi[1] - p[:, 1]) * S], 1) * over - 0.5
        cv2.fillPoly(m, [np.round(q * 16).astype(np.int32)], 1, shift=4)
        im ^= m
    return cv2.resize(im.astype(np.float32), (w, h), interpolation=cv2.INTER_AREA), lo, hi

def discs(r, keep, rmax):
    h = np.where(keep, r * r, -1e6).astype(np.float32); n = int(math.ceil(rmax)) + 1
    for ax in (1, 0):
        g = h.copy()
        for k in range(1, n + 1):
            if ax == 1:
                np.maximum(g[:, k:], h[:, :-k] - k * k, out=g[:, k:]); np.maximum(g[:, :-k], h[:, k:] - k * k, out=g[:, :-k])
            else:
                np.maximum(g[k:, :], h[:-k, :] - k * k, out=g[k:, :]); np.maximum(g[:-k, :], h[k:, :] - k * k, out=g[:-k, :])
        h = g
    return h > 0

def spikes(full):
    """(取る所, いちばん長い出っぱりの長さ)"""
    S = 0.25
    f = cv2.resize(full, None, fx=0.5, fy=0.5, interpolation=cv2.INTER_AREA)
    m = f > 0.5
    d = cv2.distanceTransform(m.astype(np.uint8), cv2.DIST_L2, cv2.DIST_MASK_PRECISE)
    win = np.ones((27, 27), np.uint8)
    around = cv2.dilate(d, win)
    top = cv2.dilate(d, np.ones((3, 3), np.uint8))
    keep = (d >= RATIO * around) & (d >= top - 0.45) & (d > 0.9)       # 尾根の近くだけで足りる
    out = discs(d + 0.35, keep, float(d.max()) + 1)
    rest = (m & ~out).astype(np.uint8)
    n, lab, st, _ = cv2.connectedComponentsWithStats(rest, connectivity=8)
    far = cv2.distanceTransform((~out).astype(np.uint8), cv2.DIST_L2, cv2.DIST_MASK_PRECISE)
    cut = np.zeros_like(m); longest = 0
    for i in range(1, n):
        x, y, w, h, a = st[i]
        if a < 4: continue
        box = (slice(max(0, y - 2), y + h + 2), slice(max(0, x - 2), x + w + 2))
        c = lab[box] == i
        reach = far[box][c].max() / S
        if reach < 9 or reach > REACH: continue
        touch = cv2.dilate(c.astype(np.uint8), np.ones((3, 3), np.uint8)) & out[box]
        k = cv2.connectedComponents(touch, connectivity=8)[0] - 1
        if k != 1: continue
        # 付け根の幅より長く出ていて、細いものだけ(角の丸みや、太い線の一部は削らない)
        ty, tx = np.where(touch > 0)
        width = math.hypot(np.ptp(ty) + 1, np.ptp(tx) + 1) / S
        if reach < 0.48 * width or width > 95: continue
        # いちばん奥が、字の外側へ向かって細くなっている(とがった先)ときだけ
        yy, xx = np.where(c & (far[box] > 0.6 * far[box][c].max()))
        if d[box][c].max() > 0.62 * around[box][c].max(): continue
        cut[box] |= c; longest = max(longest, reach)
    if longest: cut = cv2.resize(cv2.dilate(cut.astype(np.uint8), np.ones((3, 3), np.uint8)), full.shape[::-1], interpolation=cv2.INTER_NEAREST) > 0; cut &= ~(cv2.resize(out.astype(np.float32), full.shape[::-1], interpolation=cv2.INTER_LINEAR) > 0.5)
    else: cut = np.zeros(full.shape, bool)
    return cut, longest

def fits(p, t, i, j, tol):
    """i 番目から j 番目までを 1 本で書けるか。まっすぐなら "line"、2 次曲線なら制御点"""
    a, b = p[i], p[j]; q = p[i + 1:j]
    ab = b - a; n = math.hypot(ab[0], ab[1])
    if n < 1e-6: return None
    if len(q) == 0 or np.abs((q[:, 0] - a[0]) * ab[1] - (q[:, 1] - a[1]) * ab[0]).max() / n < 0.55 * tol: return "line"
    u, v = t[i], t[j]
    cr = u[0] * v[1] - u[1] * v[0]; do = u[0] * v[0] + u[1] * v[1]
    if abs(cr) < 0.03 or do < -0.1: return None
    s0 = (ab[0] * v[1] - ab[1] * v[0]) / cr; s1 = (u[0] * ab[1] - u[1] * ab[0]) / cr
    if s0 <= 0 or s1 <= 0: return None
    c = a + u * s0
    # 点を a・c・b の割合で表し、曲線の上のいちばん近い点とのずれを見る
    e1, e2 = c - a, b - a; det = e1[0] * e2[1] - e1[1] * e2[0]
    if abs(det) < 1e-6: return None
    r = q - a
    kb = (r[:, 0] * e2[1] - r[:, 1] * e2[0]) / det; kc = (e1[0] * r[:, 1] - e1[1] * r[:, 0]) / det; ka = 1 - kb - kc
    if ka.min() < -0.15 or kc.min() < -0.15: return None
    ra, rc = np.sqrt(np.maximum(ka, 0)), np.sqrt(np.maximum(kc, 0)); w = (rc / np.maximum(ra + rc, 1e-9))[:, None]
    d = (1 - w) ** 2 * a + 2 * w * (1 - w) * c + w * w * b - q
    return c if np.hypot(d[:, 0], d[:, 1]).max() < tol else None

def refit(c, tol=1.5):
    """同じ形を、もっと少ない点で書き直す。(点, 線の上の点か)"""
    p, L = trace.resample(curve(c, 12), 3.0)
    n = len(p); h = L / n
    p = trace._smooth(p, 1.3)
    t = trace._smooth(np.roll(p, -1, 0) - np.roll(p, 1, 0), 1.0)
    t /= np.maximum(np.hypot(t[:, 0], t[:, 1]), 1e-6)[:, None]
    k = np.abs(np.roll(t, -6, 0) - np.roll(t, 6, 0)).sum(1)
    st = int(np.argmin(trace._smooth(k[:, None], 6)[:, 0]))        # いちばんまっすぐな所の端から始める
    while k[(st - 1) % n] < 0.03 and st > -n: st -= 1
    p = np.roll(p, -st, 0); t = np.roll(t, -st, 0)
    p = np.vstack([p, p[:1]]); t = np.vstack([t, t[:1]])
    pts, on = [], []; i = 0
    most = max(8, n // 3)
    while i < n:
        lo, got = i + 1, "line"
        step = 8
        while True:             # 1 本で書けるいちばん遠い所まで
            j = min(n, i + step, i + most)
            r = fits(p, t, i, j, tol) if j > i + 1 else "line"
            if r is None: hi = j; break
            lo, got = j, r
            if j == n or j == i + most: hi = None; break
            step *= 2
        while hi is not None and hi - lo > 1:
            j = (lo + hi) // 2; r = fits(p, t, i, j, tol)
            if r is None: hi = j
            else: lo, got = j, r
        pts.append(p[i]); on.append(True)
        if not isinstance(got, str): pts.append(got); on.append(False)
        i = lo
    return np.round(np.array(pts)).astype(int), np.array(on)

def job(a):
    key, v = a
    base = key[0] == "base"
    cs, adv = (v, None) if base else v
    if not cs: return key, v, 0, 0
    before = sum(map(len, cs)); reach = 0
    if base:
        f, lo, hi = fill(cs)
        cut, reach = spikes(f)
        if cut.any():
            g = cv2.GaussianBlur(np.where(cut, 0, f).astype(np.float32), (0, 0), 6 * S)
            cs = trace.glyph(g, S, lo[0], 880 - hi[1])
    cs = [refit(c) for c in cs]
    return key, (cs if base else (cs, adv)), reach, before

if __name__ == "__main__":
    t0 = time.time(); got = {}
    for p in sys.argv[2].split(","): got.update(pickle.load(open(p, "rb")))
    got = {k: v for k, v in got.items() if v is not None and not isinstance(v, str)}
    if len(sys.argv) > 4: got = {k: got[k] for k in list(got)[::int(sys.argv[4])]}
    with ProcessPoolExecutor(int(sys.argv[3])) as ex: res = list(ex.map(job, got.items(), chunksize=32))
    out = {k: v for k, v, _, _ in res}; hit = {k: r for k, _, r, _ in res if r}
    pts = sum(len(c[0]) for k, v in out.items() for c in (v if k[0] == "base" else v[0]))
    print(len(out), "glyphs", "points", sum(r[3] for r in res), "->", pts, "cut", len(hit), round(time.time() - t0, 1), "s")
    pickle.dump(out, open(sys.argv[1], "wb")); pickle.dump(hit, open(sys.argv[1] + ".hit", "wb"))
