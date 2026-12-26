# -*- coding: utf-8 -*-
# できたフォントの検査: 1) 要る字が全部あるか 2) 漢字を土台の形と見比べて、線や点が消えていないか・すき間がふさがっていないか
import sys, numpy as np, cv2, unicodedata
from concurrent.futures import ProcessPoolExecutor
from fontTools.ttLib import TTFont
from PIL import Image, ImageDraw, ImageFont
NEW, BASE = (sys.argv[1] if len(sys.argv) > 1 and sys.argv[1].endswith(".ttf") else "final.ttf"), "DelaGothicOne-Regular.ttf"
def jis(a, b):
    out = []
    for r in range(a, b):
        for c in range(1, 95):
            try: out.append(bytes([r + 0xA0, c + 0xA0]).decode("euc_jp"))
            except UnicodeDecodeError: pass
    return out
P = 240; _f = {}
def pic(path, ch, sy=1.0):
    if path not in _f: _f[path] = ImageFont.truetype(path, P)
    f = _f[path]; im = Image.new("L", (P + 80, P + 120), 0)
    asc = f.getmetrics()[0]; ImageDraw.Draw(im).text((40, 60 + 0.88 * P - asc), ch, font=f, fill=255)
    a = np.asarray(im)
    if sy != 1:
        cy = 60 + (0.88 - 0.38) * P; m = np.float32([[1, 0, 0], [0, sy, cy - cy * sy]]); a = cv2.warpAffine(a, m, (a.shape[1], a.shape[0]), flags=cv2.INTER_AREA)
    return a > 127
def parts(m, least): 
    n, lab, st, _ = cv2.connectedComponentsWithStats(m.astype(np.uint8), connectivity=8); return int((st[1:, 4] > least).sum())
def judge(ch):
    a, b = pic(BASE, ch, 1.10 * 1.07), pic(NEW, ch)
    if not a.any() or not b.any(): return ch, 9, 0, 0, 0
    # 元の線のまん中(骨)が新しい形に入っているか。入っていない所のいちばん大きい広さ
    d = cv2.distanceTransform(a.astype(np.uint8), cv2.DIST_L2, 5)
    core = (d >= 0.55 * cv2.dilate(d, np.ones((25, 25), np.uint8))) & (d > 1.2)
    miss = core & ~b; n, lab, st, _ = cv2.connectedComponentsWithStats(miss.astype(np.uint8), connectivity=8)
    lost = int(st[1:, 4].max()) if n > 1 else 0
    # 元の空き(白)のまん中が残っているか
    w = cv2.distanceTransform((~a).astype(np.uint8), cv2.DIST_L2, 5); ys, xs = np.where(a); box = np.zeros_like(a); box[ys.min():ys.max() + 1, xs.min():xs.max() + 1] = True
    gap = box & (w >= 0.7 * cv2.dilate(w, np.ones((9, 9), np.uint8))) & (w > 1.6); shut = gap & b
    n, lab, st, _ = cv2.connectedComponentsWithStats(shut.astype(np.uint8), connectivity=8); closed = int(st[1:, 4].max()) if n > 1 else 0
    return ch, 0, lost, closed, parts(b, 20) - parts(a, 20)
if __name__ == "__main__":
    f = TTFont(NEW); cm = f.getBestCmap(); one, two = jis(16, 48), jis(48, 85)
    print("chars", len(cm), "missing L1", [c for c in one if ord(c) not in cm], "L2", len([c for c in two if ord(c) not in cm]))
    print("kana etc missing", [c for c in "".join(jis(1, 9)) if ord(c) not in cm][:80])
    print("extra", [c for c in "塡剝頰𠮟餅遡遜謎箸" if ord(c) not in cm])
    todo = one if len(sys.argv) < 3 else one + two
    with ProcessPoolExecutor(9) as ex: res = list(ex.map(judge, todo, chunksize=40))
    L = sorted(res, key=lambda r: -r[2]); C = sorted(res, key=lambda r: -r[3])
    print("lost  ", [(r[0], r[2]) for r in L[:40]]); print("closed", [(r[0], r[3]) for r in C[:60]])
    print("parts ", [(r[0], r[4]) for r in sorted(res, key=lambda r: r[4]) if r[4] <= -2][:40])
