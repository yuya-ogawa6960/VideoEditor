# -*- coding: utf-8 -*-
# claws.py で丸くした先と、縦の線の間に残る細いすき間を埋めて、左下をなめらかにつなげる(「相」「機」と同じ見た目にする)
#   python joins.py <出力.pkl> <元.pkl> <プロセス数> [この字だけ]
import sys, time, pickle, numpy as np, cv2
from concurrent.futures import ProcessPoolExecutor
import post, trace, claws
cv2.setNumThreads(1); S = post.S; GAP = 40
LOOSE = {"uni7A0B", "uni56CE", "uni8028"}      # 程 囎 耨
KEEP = {"uni8B90", "uni9CF3"}                # 讐 鳳 は先を削ると細かい線がくずれるので、そのまま
def smooth(f):
    m = (f > 0.5).astype(np.uint8); bad = [b for b in claws.branches(m) if claws.is_claw(b[2])]
    if not bad: return None
    g = claws.trim(f)
    if g is None: return None
    r = int(round(GAP * S)); disc = cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (2 * r + 1, 2 * r + 1))
    pad = 3 * r; big = cv2.copyMakeBorder((g > 0.5).astype(np.uint8), pad, pad, pad, pad, cv2.BORDER_CONSTANT, value=0)
    closed = cv2.morphologyEx(big, cv2.MORPH_CLOSE, disc)[pad:-pad, pad:-pad]
    for y, yy, prof in bad:
        a = min(p for p, _ in prof); b = max(q for _, q in prof); near = int(75 * S); top = max(0, yy - int(70 * S))
        # 埋めるのは、先と縦の線の間だけ(反対側のとなりの部品とはつなげない)。縦の線は、付け根で幅が広がる側にある
        r = np.flatnonzero(np.diff(np.concatenate([[0], m[max(0, yy - 2)], [0]]))); up = [(p, q) for p, q in zip(r[::2], r[1::2]) if p < prof[-1][1] and q > prof[-1][0]]
        if not up: continue
        right = up[-1][1] - prof[-1][1] >= prof[-1][0] - up[0][0]
        box = (slice(top, y + 3), slice(max(0, a - 1), b + near) if right else slice(max(0, a - near), b + 1)); g[box] = np.maximum(g[box], closed[box].astype(g.dtype))
    return g
def job(a):
    key, cs = a; f, lo, hi = post.fill(cs); c1, _ = post.spikes(f); f = np.where(c1, 0, f).astype(np.float32); g = smooth(f)
    if g is None: return key, None, 0
    n, lab, st, _ = cv2.connectedComponentsWithStats((g > 0.5).astype(np.uint8), connectivity=8)
    for i in range(1, n):
        if key[1] in LOOSE and st[i][4] < 700 * S * S: g[lab == i] = 0    # 目で見て確かめた、離れたかけら
    g = cv2.GaussianBlur(g.astype(np.float32), (0, 0), 9 * S)
    return key, [post.refit(c) for c in trace.glyph(g, S, lo[0], 880 - hi[1])], int(np.abs(f - g).sum() / S / S)
if __name__ == "__main__":
    t0 = time.time(); src = pickle.load(open(sys.argv[2], "rb")); hit = pickle.load(open("claws.pkl", "rb"))
    from fontTools.ttLib import TTFont
    cm = TTFont("DelaGothicOne-Regular.ttf").getBestCmap()
    got = {k: src[k] for k in hit}; got.update({("base", cm[ord(c)]): src[("base", cm[ord(c)])] for c in "程囎耨"}); got = {k: v for k, v in got.items() if k[1] not in KEEP}
    if len(sys.argv) > 4: want = {cm[ord(c)] for c in sys.argv[4]}; got = {k: v for k, v in got.items() if k[1] in want}
    with ProcessPoolExecutor(int(sys.argv[3])) as ex: res = [r for r in ex.map(job, got.items(), chunksize=4) if r[1]]
    pickle.dump({k: v for k, v, _ in res}, open(sys.argv[1], "wb")); pickle.dump({k: r for k, _, r in res}, open(sys.argv[1] + ".hit", "wb")); print(len(got), "->", len(res), round(time.time() - t0, 1), "s")
