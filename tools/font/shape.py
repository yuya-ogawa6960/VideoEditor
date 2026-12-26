# -*- coding: utf-8 -*-
# 字の形を画像の計算で丸くする部品(1 em = 1000 単位。S 画素 / 1 単位)
import cv2, numpy as np
from fontTools.pens.basePen import BasePen
from fontTools.ttLib import TTFont

cv2.setNumThreads(1)
S = 0.5                                      # 画素 / 単位
X0, Y0, X1, Y1 = -120, -300, 1320, 1080      # 描く範囲(単位)
W, H = int((X1 - X0) * S), int((Y1 - Y0) * S)


class Flat(BasePen):
    """曲線を折れ線にして輪郭ごとに集める"""
    def __init__(self, gs):
        super().__init__(gs)
        self.contours = []

    def _moveTo(self, p):
        self.cur = [p]

    def _lineTo(self, p):
        self.cur.append(p)

    def _qCurveToOne(self, c, p):
        a = np.array(self.cur[-1], float); c = np.array(c, float); b = np.array(p, float)
        n = max(3, int(np.hypot(*(b - a)) / 12) + 3)
        for t in np.linspace(0, 1, n + 1)[1:]:
            self.cur.append(tuple((1 - t) ** 2 * a + 2 * t * (1 - t) * c + t * t * b))

    def _curveToOne(self, c1, c2, p):
        a = np.array(self.cur[-1], float); c1 = np.array(c1, float); c2 = np.array(c2, float); b = np.array(p, float)
        for t in np.linspace(0, 1, 13)[1:]:
            self.cur.append(tuple((1 - t) ** 3 * a + 3 * t * (1 - t) ** 2 * c1 + 3 * t * t * (1 - t) * c2 + t ** 3 * b))

    def _closePath(self):
        if len(self.cur) > 2:
            self.contours.append(np.array(self.cur, float))

    _endPath = _closePath


def outline(gs, name):
    pen = Flat(gs)
    gs[name].draw(pen)
    return pen.contours


def to_px(p):
    return np.stack([(p[:, 0] - X0) * S, (Y1 - p[:, 1]) * S], 1)


def raster(contours, over=4):
    """巻き数が 0 でない所を塗る。over 倍で描いて縮め、0〜1 の濃さで返す"""
    w, h = W * over, H * over
    wind = np.zeros((h, w), np.int8)
    for c in contours:
        x, y = c[:, 0], c[:, 1]
        area = 0.5 * np.sum(x * np.roll(y, -1) - np.roll(x, -1) * y)
        if abs(area) < 1:
            continue
        m = np.zeros((h, w), np.uint8)
        cv2.fillPoly(m, [np.round((to_px(c) * over - 0.5) * 16).astype(np.int32)], 1, shift=4)
        if area > 0:
            wind += m.view(np.int8)
        else:
            wind -= m.view(np.int8)
    m = (wind != 0).astype(np.float32)
    return cv2.resize(m, (W, H), interpolation=cv2.INTER_AREA)


def signed(f):
    """濃さ f(0〜1、0.5 が縁)から、縁までの距離(画素。中が正)"""
    m = f > 0.5
    di = cv2.distanceTransform(m.astype(np.uint8), cv2.DIST_L2, cv2.DIST_MASK_PRECISE)
    do = cv2.distanceTransform((~m).astype(np.uint8), cv2.DIST_L2, cv2.DIST_MASK_PRECISE)
    return np.where(m, di - 0.5, 0.5 - do).astype(np.float32)


def union_of_discs(r, keep, rmax=None):
    """keep の画素を中心にした半径 r の円の和。符号つきの余り(正 = 中)を r² − 距離² のまま返す"""
    big = -1e6
    h = np.where(keep, r * r, big).astype(np.float32)
    n = int(np.ceil(rmax if rmax else r[keep].max())) + 2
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


def slope(d):
    """距離の山なみに沿った傾き(線の真ん中 = 0 に近い、角へ向かう枝 = 0.7 前後、それ以外 = 1)"""
    gx = (np.roll(d, -1, 1) - np.roll(d, 1, 1)) / 2
    gy = (np.roll(d, -1, 0) - np.roll(d, 1, 0)) / 2
    return np.hypot(gx, gy)


def local_max(d, r):
    """半径 r 画素の四角の中での最大"""
    k = 2 * int(r) + 1
    return cv2.dilate(d, np.ones((k, k), np.uint8))


def round_ends(f, tau=0.35, soft=1.2, lost_ratio=0.46, passes=5):
    """角へ向かって細る枝を除いて、残った円だけで描き直す(端と角が丸くなる)。
    1) 太い線の角に残る小さな切れ端は捨てる 2) 小さな点や細くなる払いが丸ごと消えたら、円を足して戻す"""
    d = signed(f)
    m = f > 0.5
    if not m.any(): return m
    ds = cv2.GaussianBlur(d, (0, 0), soft)
    keep = (d > 2.0) & (slope(ds) < tau)
    around = local_max(np.maximum(d, 0), 26)           # まわり(52 単位)でいちばん太い所
    n, lab, st, _ = cv2.connectedComponentsWithStats(cv2.dilate(keep.astype(np.uint8), np.ones((3, 3), np.uint8)), connectivity=8)
    for i in range(1, n):
        x, y, w, h = st[i, :4]
        box = (slice(y, y + h), slice(x, x + w))
        c = (lab[box] == i) & keep[box]
        if not c.any(): continue
        big, near = d[box][c].max(), around[box][c].max()
        if big < 0.56 * near and max(w, h) < 1.6 * near: keep[box] &= ~c
    rad = np.maximum(d, 0) + 0.25
    out = union_of_discs(rad, keep) > 0 if keep.any() else np.zeros_like(m)
    whole, wl, ws, _ = cv2.connectedComponentsWithStats(m.astype(np.uint8), connectivity=8)
    for i in range(1, whole):                          # 丸ごと消えた点
        part = wl == i
        if ws[i, cv2.CC_STAT_AREA] > 60 and not (out & part).any():
            add = part & (d > 0.88 * d[part].max())
            keep |= add
            out |= union_of_discs(rad, add, d[add].max()) > 0
    for _ in range(passes):                            # 払いの先など、大きく欠けた所
        lost = m & ~out
        dl = cv2.distanceTransform(lost.astype(np.uint8), cv2.DIST_L2, cv2.DIST_MASK_PRECISE)
        n, lab, st, _ = cv2.connectedComponentsWithStats((dl > 1).astype(np.uint8), connectivity=8)
        add = np.zeros_like(m)
        for i in range(1, n):
            if st[i, cv2.CC_STAT_AREA] < 20: continue
            c = lab == i
            j = np.argmax(np.where(c, dl, 0)); y, x = divmod(j, m.shape[1])
            if dl[y, x] > lost_ratio * around[y, x] and d[y, x] > 0.66 * around[y, x]: add[y, x] = True
        if not add.any(): break
        # 足す円の中心は、欠けた所の真ん中の近くで、元の字の中にいちばん大きく入る所
        k = np.ones((9, 9), np.uint8)
        spot = cv2.dilate(add.astype(np.uint8), k) > 0
        top = cv2.dilate(np.where(spot, d, 0).astype(np.float32), np.ones((17, 17), np.uint8))
        add = spot & (d >= top - 0.05) & (d > 2)
        if not add.any(): break
        keep |= add
        out |= union_of_discs(rad, add, d[add].max()) > 0
    n, lab, st, _ = cv2.connectedComponentsWithStats(out.astype(np.uint8), connectivity=8)
    for i in range(1, n):
        if st[i, cv2.CC_STAT_AREA] < 90: out[lab == i] = False
    return out


def round_white(m, r=16.0, tau=0.45):
    """中の空き(白)の角も丸くする。半径は r 単位まで。細い空きはつぶさず、端だけ丸くする"""
    R = r * S
    d = cv2.distanceTransform((~m).astype(np.uint8), cv2.DIST_L2, cv2.DIST_MASK_PRECISE)
    ds = cv2.GaussianBlur(d, (0, 0), 0.9)
    keep = (d >= R) | ((d > 0.9) & (slope(ds) < tau))
    near = cv2.dilate(m.astype(np.uint8), np.ones((3, 3), np.uint8), iterations=int(R) + 2) > 0
    white = (union_of_discs(np.minimum(d, R) + 0.25, keep & near, R + 1) > 0) | (d >= R)
    lost = ~m & ~white
    # 丸ごと消えた小さな空きは、元のまま残す
    n, lab = cv2.connectedComponents((~m).astype(np.uint8), connectivity=4)
    left = np.bincount(lab[white & ~m].ravel(), minlength=n)
    for i in range(1, n):
        if left[i] == 0: white |= lab == i
    return ~(white & ~m)


def field(mask, sigma):
    return cv2.GaussianBlur(mask.astype(np.float32), (0, 0), sigma * S)
