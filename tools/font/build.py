# -*- coding: utf-8 -*-
# フォントを組み立てる: かな・英数字・記号は自分の骨組み、そのほか(漢字など)は土台の形を丸めたもの
import sys, os, time, math, pickle, numpy as np, cv2
from concurrent.futures import ProcessPoolExecutor
from fontTools.ttLib import TTFont
from fontTools.pens.ttGlyphPen import TTGlyphPen
import shape, draw, compose as C, trace
from draw import M, Q, soften
from hand import HAND

BASE = "DelaGothicOne-Regular.ttf"
SY, CY = 1.10, 380          # 土台の字を縦に伸ばす倍率と、その中心
OWN = "".join(HAND) + "".join(list(C.HIRA) + list(C.KATA) + list(C.VOICED) + list(C.SEMI) + list(C.SMALL) + list(C.SYM)) + "♡♥☆★○◯●◎゛゜"
_b = {}

def own(ch):
    adv = 1000
    f = draw.draw(HAND[ch], draw.Canvas()) if ch in HAND else C.kana(ch)
    if f is None: f = C.symbol(ch)
    if f is None and C.has_letter(ch): f, adv = C.letter(ch)
    if f is None: return None
    return trace.glyph(soften(f, 9), Q, -M, -M), adv

def rounded(name):
    if not _b:
        _b["f"] = TTFont(BASE); _b["g"] = _b["f"].getGlyphSet()
    cs = shape.outline(_b["g"], name)
    if not cs: return None
    cs = [np.stack([p[:, 0], CY + (p[:, 1] - CY) * SY], 1) for p in cs]
    a = shape.raster(cs)
    ys, xs = np.where(a > 0.02)
    y0, y1, x0, x1 = max(0, ys.min() - 24), ys.max() + 25, max(0, xs.min() - 24), xs.max() + 25     # 字のある所だけ計算する
    m = shape.round_white(shape.round_ends(a[y0:y1, x0:x1].copy()))
    f = shape.field(m, 6)
    return trace.glyph(f, shape.S, shape.X0 + x0 / shape.S, -(shape.Y1 - 880) + y0 / shape.S)

def job(a):
    kind, key = a
    try:
        return a, (own(key) if kind == "own" else rounded(key))
    except Exception as e:
        return a, "ERR " + repr(e)

if __name__ == "__main__":
    out, chars = sys.argv[1], sys.argv[2]
    t0 = time.time()
    f = TTFont(BASE); cm = f.getBestCmap()
    if chars == "ALL": chars = "".join(chr(c) for c in cm) + OWN + "".join(C.LATIN) + "".join(C.ACCENT)
    jobs = []
    for ch in dict.fromkeys(chars):
        if ch in OWN or C.has_letter(ch): jobs.append(("own", ch))
        elif ord(ch) in cm: jobs.append(("base", cm[ord(ch)]))
    part = len(sys.argv) > 3 and sys.argv[3]
    if part: jobs = [j for j in jobs if j[0] == part]
    with ProcessPoolExecutor(int(sys.argv[4]) if len(sys.argv) > 4 else 9) as ex: got = dict(ex.map(job, jobs, chunksize=8))
    bad = {k: v for k, v in got.items() if isinstance(v, str) or v is None}
    print(len(jobs), "glyphs", round(time.time() - t0, 1), "s", "bad", list(bad.items())[:6])
    pickle.dump(got, open(out, "wb"))
