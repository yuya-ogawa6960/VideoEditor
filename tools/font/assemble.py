# -*- coding: utf-8 -*-
# 輪郭のデータからフォントのファイルを組み立てる
import sys, os, json, pickle, time, numpy as np
from fontTools.ttLib import TTFont
from fontTools.fontBuilder import FontBuilder
from fontTools.pens.ttGlyphPen import TTGlyphPen
from fontTools.feaLib.builder import addOpenTypeFeaturesFromString

BASE = "DelaGothicOne-Regular.ttf"
FAMILY, FAMILY_JA, PS = "VM Punimaru", "ぷにまるポップ", "VMPunimaru-Regular"
VERSION = "1.000"
ASC, DESC = 980, -220       # 1 行の高さ。字の真ん中と行の真ん中がそろうように、上下を同じだけ取る
COPY = ("Copyright 2026 The Video Mania Project (kana, letters, digits and symbols). "
        "Kanji and some other glyphs are modified from Dela Gothic One, "
        "Copyright 2020 The Dela Gothic Project Authors (https://github.com/syakuzen/DelaGothic)")
LIC = "This Font Software is licensed under the SIL Open Font License, Version 1.1. This license is available with a FAQ at: https://openfontlicense.org"

def simple(cs):
    """輪郭 = (点, 線の上の点か)"""
    pen = TTGlyphPen(None)
    for c, on in cs:
        q = [tuple(int(v) for v in p) for p in c]; n = len(q); s = int(np.argmax(on))
        pen.moveTo(q[s]); i = 1
        while i <= n:
            a = (s + i) % n
            if on[a]:
                if i < n: pen.lineTo(q[a])
                i += 1
            else: pen.qCurveTo(q[a], q[(a + 1) % n]); i += 2
        pen.closePath()
    return pen.glyph(dropImpliedOnCurves=True)

def moved(cs, dx, dy):
    return [(c + np.array([dx, dy]), on) for c, on in cs]

# 字の大きさのつりあい(横, 縦): 漢字を少し高く、かなを少し小さくして、並べたときに同じ大きさに見えるようにする
KANJI, KANA = (1.015, 1.07), (0.965, 0.965)
NUDGE = json.load(open("nudge.json", encoding="utf-8")) if os.path.exists("nudge.json") else {}

def area(p): x, y = p[:, 0], p[:, 1]; return float(np.dot(x, np.roll(y, -1)) - np.dot(y, np.roll(x, -1))) / 2

def swept(cs):
    """木へん・のぎへんの左はらいの先が、本体から離れて小さなかけらになったものを捨てる"""
    if len(cs) < 2: return cs
    sign = np.sign(max((area(p) for p, _ in cs), key=abs)); left = min(p[:, 0].min() for p, _ in cs); out = []
    for p, on in cs:
        a, w, h = area(p), np.ptp(p[:, 0]), np.ptp(p[:, 1])
        tip = np.sign(a) == sign and abs(a) < 5000 and p[:, 0].min() < left + 45 and h > 1.25 * w and w < 85 and p[:, 1].max() < 420
        if not tip: out.append((p, on))
    return out

def fitted(ch, cs):
    c = ord(ch)
    if ch in "々〆" or 0x3400 <= c <= 0x9FFF or 0xF900 <= c <= 0xFAFF or c >= 0x20000: (sx, sy), (dx, dy), cs = KANJI, (0, 0), swept(cs)
    elif 0x3041 <= c <= 0x3096 or 0x30A1 <= c <= 0x30FA or ch in "ー゛゜": (sx, sy), (dx, dy) = KANA, NUDGE.get(ch, (0, 0))
    else: return cs
    return [(np.stack([500 + (p[:, 0] - 500) * sx + dx, 380 + (p[:, 1] - 380) * sy + dy], 1).round(), on) for p, on in cs]

def turned(cs, cx=500, cy=380):
    """右へ 90 度回す(縦書きの「ー」など)"""
    return [(np.stack([cx + (c[:, 1] - cy), cy - (c[:, 0] - cx)], 1), on) for c, on in cs]

def make(pkl, out):
    got = {}
    for part in pkl.split(","): got.update(pickle.load(open(part, "rb")))
    got = {k: v for k, v in got.items() if v is not None and not isinstance(v, str)}
    b = TTFont(BASE); cm = b.getBestCmap(); hm = b["hmtx"]
    glyphs, metrics, cmap, shapes = {}, {}, {}, {}
    def add(name, cs, adv):
        glyphs[name] = simple(cs) if cs else TTGlyphPen(None).glyph()
        metrics[name] = (int(adv), 0); shapes[name] = cs
    box = [(np.array(p), np.ones(len(p), bool)) for p in ([(100, -20), (100, 780), (900, 780), (900, -20)], [(180, 60), (820, 60), (820, 700), (180, 700)])]
    pen = TTGlyphPen(None)
    for p, _ in box:
        pen.moveTo(tuple(int(v) for v in p[0])); [pen.lineTo(tuple(int(v) for v in q)) for q in p[1:]]; pen.closePath()
    glyphs[".notdef"] = pen.glyph(); metrics[".notdef"] = (1000, 0); shapes[".notdef"] = box
    order = [".notdef"]
    def nm(c): return "uni%04X" % c if c < 0x10000 else "u%05X" % c
    codes = sorted(set(cm) | {ord(k[1]) for k in got if k[0] == "own"})
    for c in codes:
        ch = chr(c); n = nm(c)
        if ("own", ch) in got: cs, adv = got[("own", ch)]
        elif c in cm and ("base", cm[c]) in got: cs, adv = got[("base", cm[c])], hm[cm[c]][0]
        elif c in cm and not hasattr(b["glyf"][cm[c]], "endPtsOfContours") and b["glyf"][cm[c]].numberOfContours == 0: cs, adv = None, hm[cm[c]][0]
        elif c in cm and c in (0x20, 0xA0, 0x3000): cs, adv = None, hm[cm[c]][0]
        else: continue
        if cs: cs = fitted(ch, cs)
        add(n, cs, adv); cmap[c] = n; order.append(n)
    # 全角の英数字は、半角の形を 1000 の枠の真ん中へ
    for c in range(0x21, 0x7F):
        w = c + 0xFEE0
        if c in cmap and shapes[nm(c)] and (("own", chr(w)) not in got):
            n = nm(w); cs = shapes[nm(c)]; adv = metrics[nm(c)][0]
            add(n, moved(cs, (1000 - adv) // 2, 0), 1000)
            if n not in order: order.append(n)
            cmap[w] = n
    # 縦書きの形
    vert = []
    def alt(ch, f):
        c = ord(ch)
        if c not in cmap or not shapes[nm(c)]: return
        n = nm(c) + ".vert"; add(n, f(shapes[nm(c)]), 1000); order.append(n); vert.append((nm(c), n))
    for ch in "ー〜～…‥「」『』（）【】〔〕［］｛｝〈〉《》－＝→←—": alt(ch, turned)
    for ch in "、。，．": alt(ch, lambda cs: moved(cs, 560, 560))
    for ch in "ぁぃぅぇぉっゃゅょゎァィゥェォッャュョヮヵヶ": alt(ch, lambda cs: moved(cs, 95, 95))
    fb = FontBuilder(1000, isTTF=True)
    fb.setupGlyphOrder(order); fb.setupCharacterMap(cmap); fb.setupGlyf(glyphs)
    g = fb.font["glyf"]
    ys, ye = [], []
    for n in order:
        gl = g[n]
        if gl.numberOfContours: metrics[n] = (metrics[n][0], gl.xMin); ys.append(gl.yMax); ye.append(gl.yMin)
    fb.setupHorizontalMetrics(metrics)
    fb.setupHorizontalHeader(ascent=ASC, descent=DESC)
    fb.setupVerticalMetrics({n: (1000, 880 - (g[n].yMax if g[n].numberOfContours else 880)) for n in order})
    fb.setupVerticalHeader(ascent=500, descent=-500)
    names = dict(copyright=COPY, familyName=dict(en=FAMILY, ja=FAMILY_JA), styleName=dict(en="Regular", ja="Regular"),
                 uniqueFontIdentifier=VERSION + ";" + PS, fullName=dict(en=FAMILY, ja=FAMILY_JA), psName=PS, version="Version " + VERSION,
                 manufacturer="Video Mania", licenseDescription=LIC, licenseInfoURL="https://openfontlicense.org")
    fb.setupNameTable(names)
    fb.setupOS2(sTypoAscender=ASC, sTypoDescender=DESC, sTypoLineGap=0, usWinAscent=max(ASC, max(ys)), usWinDescent=max(-DESC, -min(ye)), sxHeight=535, sCapHeight=745,
                usWeightClass=400, fsSelection=64, achVendID="VMAN", fsType=0, version=4)
    fb.updateHead(fontRevision=1.0)
    fb.setupPost(keepGlyphNames=False, underlinePosition=-180, underlineThickness=90)
    fb.setupDummyDSIG() if False else None
    fea = "languagesystem DFLT dflt;\nlanguagesystem kana dflt;\nlanguagesystem hani dflt;\nfeature vert {\n" + "".join("  sub %s by %s;\n" % v for v in vert) + "} vert;\n"
    addOpenTypeFeaturesFromString(fb.font, fea)
    b2 = b["OS/2"]; o = fb.font["OS/2"]
    for k in ("ulUnicodeRange1", "ulUnicodeRange2", "ulUnicodeRange3", "ulUnicodeRange4", "ulCodePageRange1", "ulCodePageRange2"):
        setattr(o, k, getattr(b2, k, 0))
    fb.save(out)
    return len(order), len(cmap), max(ys), min(ye)

if __name__ == "__main__":
    t = time.time(); print(make(sys.argv[1], sys.argv[2]), round(time.time() - t, 1), "s")
