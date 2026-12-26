# -*- coding: utf-8 -*-
# 文字ごとの形(0〜1 の濃さの画像)を作る。画像の座標は draw.py の Canvas(余白 M、Q 画素 / 単位)
import numpy as np, cv2, math
import draw
from draw import Canvas, paint, soften, spline, M, Q
from hira import HIRA
from kata import KATA
from latin import LATIN, SYM, ACCENT, TOPS

KANA_W = 1.04
KATA_W = 1.0
# 線の少ない字は、もう一段太くする(込み入った字は、すき間が残るようにそのまま)
EXTRA = {}
for k, chars in ((1.12, "いくこしつてとのへろんひ"), (1.07, "うけらそよるわち"), (1.04, "せたふみもやゆれをえかりさ"),
                 (1.09, "アイウクコスソトニノハヒフヘメリレロワン"), (1.05, "エナムユヨマミタサケカテラル")):
    for c in chars: EXTRA[c] = k
CV = Canvas()

VOICED = {a: b for a, b in zip("がぎぐげござじずぜぞだぢづでどばびぶべぼゔ", "かきくけこさしすせそたちつてとはひふへほう")}
VOICED.update({a: b for a, b in zip("ガギグゲゴザジズゼゾダヂヅデドバビブベボヴヷヸヹヺ", "カキクケコサシスセソタチツテトハヒフヘホウワヰヱヲ")})
SEMI = {a: b for a, b in zip("ぱぴぷぺぽパピプペポ", "はひふへほハヒフヘホ")}
SMALL = {a: b for a, b in zip("ぁぃぅぇぉっゃゅょゎァィゥェォッャュョヮヵヶ", "あいうえおつやゆよわアイウエオツヤユヨワカケ")}

# 濁点の位置(字ごと)。((1本目の上, 下), (2本目の上, 下), 太さ, 元の字の縮め方 (横, 縦, 右へ, 下へ))
MARK = (((772, 62), (812, 168)), ((892, 38), (932, 144)), 104, (0.925, 0.925, 0, 72))
MARKS = {
    "で": (((742, 392), (780, 500)), ((872, 364), (910, 472)), 110, None),
    "じ": (((560, 190), (604, 312)), ((712, 158), (756, 280)), 122, None),
    "ど": (((640, 62), (678, 160)), ((768, 38), (806, 136)), 106, (0.97, 0.96, 0, 38)),
    "ぐ": (((742, 400), (780, 508)), ((872, 372), (910, 480)), 112, None),
    "べ": (((672, 170), (716, 285)), ((812, 142), (856, 257)), 118, None),
    "ベ": (((672, 165), (716, 280)), ((812, 137), (856, 252)), 118, None),
    "ド": (((622, 130), (664, 242)), ((760, 104), (802, 216)), 118, None),
    "ジ": (((610, 118), (652, 226)), ((742, 92), (784, 200)), 108, (0.97, 0.97, 0, 30)),
    "ゴ": (((770, 34), (806, 120)), ((886, 14), (922, 100)), 92, (0.93, 0.88, 0, 120)),
}
RING = (866, 122, 70, 62)
RINGS = {"ぺ": (768, 210, 80, 70), "ペ": (768, 202, 80, 70)}


def scaled(sx, sy, dx, dy):
    return lambda p: np.stack([p[:, 0] * sx + dx, p[:, 1] * sy + dy], 1)


def puff(ch):
    """線の端のふくらみ。線の少ない字ほど、ぷっくりさせる"""
    draw.BULGE, draw.WAIST = (0.10, 0.05) if EXTRA.get(ch, 1.0) >= 1.07 else (0.07, 0.04)


def fill_pin(ch, f):
    """線の太さで針の穴のように残った空きは、ふさいで面にする"""
    if ch not in "ャ": return f
    n, lab, st, _ = cv2.connectedComponentsWithStats((f <= 0.5).astype(np.uint8), connectivity=4)
    for i in range(1, n):
        if st[i, cv2.CC_STAT_AREA] < 3200 * Q * Q: f = np.where(lab == i, 1.0, f).astype(np.float32)
    return f


def base(ch):
    if ch in HIRA: return HIRA[ch], KANA_W * EXTRA.get(ch, 1.0)
    if ch in KATA: return KATA[ch], KATA_W * EXTRA.get(ch, 1.0)
    return None, 1.0


def close_corners(f, r):
    """へこんだ角を半径 r 単位で丸く埋める"""
    r = r * Q
    m = f > 0.5
    do = cv2.distanceTransform((~m).astype(np.uint8), cv2.DIST_L2, cv2.DIST_MASK_PRECISE)
    big = do <= r + 0.25
    di = cv2.distanceTransform(big.astype(np.uint8), cv2.DIST_L2, cv2.DIST_MASK_PRECISE)
    return np.maximum(f, (di > r + 0.5).astype(np.float32))


def cut_around(f, mark, gap):
    m = mark > 0.5
    do = cv2.distanceTransform((~m).astype(np.uint8), cv2.DIST_L2, cv2.DIST_MASK_PRECISE)
    return np.maximum(np.where(do <= gap * Q, 0, f), mark)


def pills(marks, width):
    c = CV; img = c.blank()
    for a, b in marks:
        path = spline(np.array([a, b], float))
        c.stroke(img, path, draw.brush(path, width / 2, False, bulge=0.03, waist=0.0))
    return c.down(img)


def ring(x, y, r, w):
    c = CV; img = c.blank()
    t = np.linspace(0, 2 * math.pi, 80, endpoint=False)
    path = np.stack([x + r * np.cos(t), y + r * np.sin(t)], 1)
    c.stroke(img, path, np.full(len(path), w / 2))
    return c.down(img)


def kana(ch):
    """かな 1 字。(濃さの画像, 送り幅)"""
    b, w = base(ch)
    puff(ch)
    if b is not None:
        return fill_pin(ch, close_corners(draw.draw(b, CV, w), 15))
    if ch in VOICED or ch in SEMI:
        semi = ch in SEMI
        o = SEMI[ch] if semi else VOICED[ch]
        b, w = base(o); puff(o)
        if b is None: return None
        m1, m2, mw, tf = MARKS.get(ch, MARK)
        if semi:
            tf = None if ch in RINGS else (0.925, 0.925, 0, 72)
        k = 1.0 if tf is None else 0.965
        f = close_corners(draw.draw(b, CV, w * k, None if tf is None else scaled(*tf)), 15)
        mark = ring(*RINGS.get(ch, RING)) if semi else pills((m1, m2), mw)
        return cut_around(f, mark, 34)
    if ch in SMALL:
        b, w = base(SMALL[ch])
        s = 0.77
        if ch == "ャ": w *= 0.92
        return fill_pin(ch, close_corners(draw.draw(b, CV, w * 0.88, scaled(s, s, 500 * (1 - s), 965 - 965 * s), gap=40), 12))
    return None


def symbol(ch):
    if ch in SYM:
        return close_corners(draw.draw((SYM[ch][0], SYM[ch][1]), CV, 1.0, gap=40), 12)
    if ch == "゛": return pills((((112, 92), (152, 198)), ((232, 68), (272, 174))), 104)      # 前の字の右上に付くよう、左に寄せる
    if ch == "゜": return ring(182, 146, 70, 62)
    if ch in "♡♥":
        return heart(ch == "♥")
    if ch in "☆★":
        return star(ch == "★")
    if ch in "○◯●◎〇":
        c = CV; img = c.blank(); R = {"◯": 385}.get(ch, 350)
        if ch == "●": cv2.circle(img, (int((500 + M) * Q * 4), int((505 + M) * Q * 4)), int(400 * Q * 4), 1, -1)
        else:
            t = np.linspace(0, 2 * math.pi, 220, endpoint=False)
            for r, w in ([(R, 150)] if ch != "◎" else [(365, 110), (165, 110)]):
                c.stroke(img, np.stack([500 + r * np.cos(t), 505 + r * np.sin(t)], 1), np.full(220, w / 2))
        return c.down(img)
    return None


def inset(f, r):
    """形を内側へ r 単位だけ小さくしたもの"""
    d = cv2.distanceTransform((f > 0.5).astype(np.uint8), cv2.DIST_L2, cv2.DIST_MASK_PRECISE)
    return (d > r * Q).astype(np.float32)


def solid(path, r):
    """形を中まで塗って、角を r 単位で丸くふくらませる"""
    img = CV.blank()
    k = Q * 4
    cv2.fillPoly(img, [np.round((path + M) * k * 16).astype(np.int32)], 1, cv2.LINE_8, 4)
    n = len(path)
    p = np.vstack([np.linspace(path[i], path[(i + 1) % n], max(2, int(np.hypot(*(path[(i + 1) % n] - path[i])) / 6)), endpoint=False) for i in range(n)])
    CV.stroke(img, p, np.full(len(p), r))
    return CV.down(img)


def heart(filled):
    img = CV.blank()
    for x in (298, 702):        # 大きな丸から、下のとがった所の小さな丸へ細る線を 2 本
        t = np.linspace(0, 1, 160)[:, None]
        path = (1 - t) * np.array([[x, 370.0]]) + t * np.array([[500.0, 838.0]])
        CV.stroke(img, path, (1 - t[:, 0]) * 238 + t[:, 0] * 66)
    big = soften(CV.down(img), 8)
    return big if filled else np.clip(big - inset(big, 112), 0, 1)


def star_path(cx, cy, r1, r2):
    a = [(-90 + 36 * i) * math.pi / 180 for i in range(10)]
    return np.array([[cx + (r1 if i % 2 == 0 else r2) * math.cos(v), cy + (r1 if i % 2 == 0 else r2) * math.sin(v)] for i, v in enumerate(a)])


def star(filled):
    big = close_corners(solid(star_path(500, 540, 372, 200), 82), 30)
    return big if filled else np.clip(big - inset(big, 108), 0, 1)


def latin(ch):
    adv, w, strokes = LATIN[ch]
    k = 1.10 if ch.isupper() or ch.isdigit() or ch in "!?&" else 1.06 if ch.islower() else 1.0
    return close_corners(draw.draw((w, strokes), CV, k, gap=44), 12), adv


def shifted(spec, dx, dy):
    """線の書き方の数字を、横と縦にずらす"""
    out = []
    for s in spec:
        parts = []
        for q in s.split():
            if q == "@" or q.startswith("*"): parts.append(q)
            else:
                v = [float(x) for x in q.split(",")]
                parts.append(",".join(str(x) for x in [v[0] + dx, v[1] + dy] + v[2:]))
        out.append(" ".join(parts))
    return out


def accented(ch):
    b, kind = ACCENT[ch]
    adv, w, strokes = LATIN[b]
    upper = b.isupper()
    k = 1.10 if upper else 1.06
    if b == "i":        # 点を取って、印の分だけ左右をあける
        strokes = [strokes[0]]
    if b in "iI":
        adv += 60; strokes = shifted(strokes, 30, 0)
    cx = {"a": 312, "c": 300, "e": 312, "i": 185, "n": 330, "o": 325, "u": 325, "y": 316,
          "A": 400, "C": 390, "E": 350, "I": 195, "N": 400, "O": 410, "U": 390, "Y": 375}[b]
    f = close_corners(draw.draw((w, strokes), CV, k, gap=44), 12)
    if kind == "tail":
        t = draw.draw((92, ["%d,806 %d,866 %d,905 %d,966 %d,962" % (cx + 6, cx + 12, cx + 62, cx + 6, cx - 72)]), CV, 1.0, gap=30)
        return close_corners(np.maximum(f, t), 12), adv
    tw, top = TOPS[kind]
    m = draw.draw((tw, shifted(top, cx, -204 if upper else 0)), CV, 1.0, gap=30)
    return cut_around(f, m, 30), adv


def letter(ch):
    """英数字・記号・アクセント付きの文字"""
    return accented(ch) if ch in ACCENT else latin(ch)


def has_letter(ch):
    return ch in LATIN or ch in ACCENT
