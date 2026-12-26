# -*- coding: utf-8 -*-
# 濃さの画像 → なめらかな 2 次曲線の輪郭(TrueType)
import numpy as np, cv2
UP = 4

def contours(f, q, left, top):
    """f の 0.5 の線を、単位の座標の点の列にする。left/top は画像の左上の座標(単位、y は下へ)。返す y は下向きのまま"""
    big = cv2.resize(f, None, fx=UP, fy=UP, interpolation=cv2.INTER_CUBIC)
    cs, hi = cv2.findContours((big > 0.5).astype(np.uint8), cv2.RETR_CCOMP, cv2.CHAIN_APPROX_NONE)
    out = []
    for i, c in enumerate(cs):
        p = c[:, 0, :].astype(float)
        if len(p) < 30: continue
        p = (p + 0.5) / UP / q + np.array([left, top])
        hole = hi[0][i][3] >= 0
        a = 0.5 * np.sum(p[:, 0] * np.roll(p[:, 1], -1) - np.roll(p[:, 0], -1) * p[:, 1])
        if abs(a) < (700 if hole else 900): continue        # ごみ・針の穴
        out.append((p, hole))
    return out

def _smooth(x, s):
    n = len(x); k = int(4 * s) + 1
    if 2 * k + 1 > n: k = (n - 1) // 2
    w = np.exp(-0.5 * (np.arange(-k, k + 1) / s) ** 2); w /= w.sum()
    return sum(w[j + k] * np.roll(x, -j, 0) for j in range(-k, k + 1))

def resample(p, step):
    d = np.hypot(*(np.roll(p, -1, 0) - p).T); L = np.concatenate([[0], np.cumsum(d)])
    n = max(24, int(L[-1] / step))
    s = np.linspace(0, L[-1], n, endpoint=False)
    q = np.vstack([p, p[:1]])
    return np.stack([np.interp(s, L, q[:, 0]), np.interp(s, L, q[:, 1])], 1), L[-1]

def fit(p, tol=1.6, longest=150.0):
    """閉じた輪郭を、制御点だけの 2 次 B スプラインに合わせる"""
    p, L = resample(p, 2.0)
    p = _smooth(p, 1.6)
    n = len(p); h = L / n
    t = _smooth(np.roll(p, -1, 0) - np.roll(p, 1, 0), 3)
    ang = np.unwrap(np.arctan2(t[:, 1], t[:, 0]))
    k = np.abs(np.roll(ang, -3) - np.roll(ang, 3)); k = np.minimum(k, np.abs(2 * np.pi - k)) / (6 * h)
    k = _smooth(k[:, None], 5)[:, 0]
    rho = k / (np.pi / 3.6) + 1 / longest
    rho = _smooth(rho[:, None], 9)[:, 0]
    best = None
    for mul in (1.0, 1.25, 1.55, 1.95, 2.5):
        m = max(6, int(np.ceil(rho.sum() * h * mul)))
        u = np.cumsum(rho); u = (u - rho / 2) / u[-1] * m
        i = np.floor(u).astype(int) % m; f = u - np.floor(u)
        A = np.zeros((n, m))
        r = np.arange(n)
        A[r, (i - 1) % m] += 0.5 * (1 - f) ** 2
        A[r, i] += 0.5 * (-2 * f * f + 2 * f + 1)
        A[r, (i + 1) % m] += 0.5 * f * f
        c = np.linalg.solve(A.T @ A + 1e-6 * np.eye(m), A.T @ p)
        e = np.hypot(*(A @ c - p).T).max()
        best = c
        if e < tol: break
    return best

def glyph(f, q, left, top, base=880):
    """[(制御点の配列(字の座標、y は上へ), 穴か)]"""
    res = []
    for p, hole in contours(f, q, left, top):
        c = fit(p)
        c = np.stack([c[:, 0], base - c[:, 1]], 1)
        x, y = c[:, 0], c[:, 1]
        area = 0.5 * np.sum(x * np.roll(y, -1) - np.roll(x, -1) * y)
        want = 1 if hole else -1        # TrueType: 外側は時計回り(面積が負)
        if (area > 0) != (want > 0): c = c[::-1]
        res.append(np.round(c).astype(int))
    return res

def write(pen, cs):
    for c in cs:
        s = tuple(np.round((c[-1] + c[0]) / 2).astype(int).tolist())
        pen.moveTo(s)
        pen.qCurveTo(*[tuple(int(v) for v in q) for q in c], s)
        pen.closePath()
