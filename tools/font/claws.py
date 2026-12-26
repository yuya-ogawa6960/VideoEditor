# -*- coding: utf-8 -*-
# 木へん・のぎへん・米へんなどに残る、つめのように細長く垂れた先を取り、丸い端にする。変わる字だけを作り直す
#   python claws.py <出力.pkl> <元.pkl> <プロセス数> [この字だけ]
# つめと本当の線の見分け: 本当の線は先からすぐ同じ太さになる。つめは先から付け根まで、ずっと細いまま少しずつ太くなる
import sys, time, pickle, numpy as np, cv2
from concurrent.futures import ProcessPoolExecutor
import post, trace
cv2.setNumThreads(1)
S = post.S; R = 38
def branches(m):
    """下へ垂れて終わる枝。(下の端の行, 付け根の行, 行ごとの左右)"""
    ys, _ = np.where(m); T, B = ys.min(), ys.max(); H = B - T; out = []; memo = {}
    def runs(y):
        if y not in memo: r = np.flatnonzero(np.diff(np.concatenate([[0], m[y], [0]]))); memo[y] = list(zip(r[::2].tolist(), r[1::2].tolist()))
        return memo[y]
    for y in range(B, T + int(0.35 * H), -1):
        for a, b in runs(y):
            if y < B and m[y + 1, a:b].any(): continue
            prof = [(a, b)]; yy = y
            while yy - 1 > T and len(prof) < 260 * S:
                up = [r for r in runs(yy - 1) if r[0] < prof[-1][1] and r[1] > prof[-1][0]]
                if len(up) != 1 or up[0][1] - up[0][0] > 150 * S: break
                u = up[0]
                if len([r for r in runs(yy) if r[0] < u[1] and r[1] > u[0]]) > 1: break
                prof.append(u); yy -= 1
            out.append((y, yy, prof))
    return out
def is_claw(prof):
    w = np.array([q - p for p, q in prof]) / S; n = len(w) / S
    if n < 26: return False
    v = np.interp(np.linspace(0, 1, 6), np.linspace(0, 1, len(w)), w)
    return v[1] <= 58 and v[2] <= 76 and v[3] <= 95 and v[5] <= 128 and v[5] >= 1.2 * v[1] and v[4] >= v[2] - 2
def trim(f):
    m = (f > 0.5).astype(np.uint8); bad = [b for b in branches(m) if is_claw(b[2])]
    if not bad: return None
    r = int(round(R * S)); disc = cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (2 * r + 1, 2 * r + 1)); opened = cv2.morphologyEx(m, cv2.MORPH_OPEN, disc); g = f.copy()
    for y, yy, prof in bad:
        a = min(p for p, _ in prof) - 3; b = max(q for _, q in prof) + 3; top = max(0, yy - int(60 * S))
        box = (slice(top, y + 3), slice(max(0, a), b)); g[box] = np.where(opened[box] > 0, g[box], 0)
    return g
def job(a):
    key, cs = a; f, lo, hi = post.fill(cs); c1, _ = post.spikes(f); f = np.where(c1, 0, f).astype(np.float32); g = trim(f)
    if g is None: return key, None, 0
    # 切り離された小さなかけらは残さない
    n, lab, st, _ = cv2.connectedComponentsWithStats((g > 0.5).astype(np.uint8), connectivity=8); n0, _, st0, _ = cv2.connectedComponentsWithStats((f > 0.5).astype(np.uint8), connectivity=8); small = min([s[4] for s in st0[1:]] + [10 ** 9])
    for i in range(1, n):
        if st[i][4] < min(small, 900): g[lab == i] = 0
    lost = float((f - g).clip(0).sum()) / S / S
    if lost < 300: return key, None, 0
    g = cv2.GaussianBlur(g.astype(np.float32), (0, 0), 6 * S)
    return key, [post.refit(c) for c in trace.glyph(g, S, lo[0], 880 - hi[1])], int(lost)
if __name__ == "__main__":
    t0 = time.time(); got = pickle.load(open(sys.argv[2], "rb")); got = {k: v for k, v in got.items() if v is not None and not isinstance(v, str) and k[0] == "base" and v}
    from fontTools.ttLib import TTFont
    cm = TTFont("DelaGothicOne-Regular.ttf").getBestCmap()
    kanji = {n for c, n in cm.items() if 0x3400 <= c <= 0x9FFF or 0xF900 <= c <= 0xFAFF or c >= 0x20000}; got = {k: v for k, v in got.items() if k[1] in kanji}
    if len(sys.argv) > 4:
        want = {cm[ord(c)] for c in sys.argv[4]}; got = {k: v for k, v in got.items() if k[1] in want}
    with ProcessPoolExecutor(int(sys.argv[3])) as ex: res = [r for r in ex.map(job, got.items(), chunksize=48 if len(got) > 500 else 4) if r[1]]
    pickle.dump({k: v for k, v, _ in res}, open(sys.argv[1], "wb")); pickle.dump({k: r for k, _, r in res}, open(sys.argv[1] + ".hit", "wb"))
    print(len(got), "->", len(res), round(time.time() - t0, 1), "s")
