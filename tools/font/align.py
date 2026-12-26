# -*- coding: utf-8 -*-
# 字の置き場所の検査: 種類ごとに、大きさ・まん中・足元がそろっているか
import sys, numpy as np
from fontTools.ttLib import TTFont
f = TTFont(sys.argv[1]); cm = f.getBestCmap(); g = f["glyf"]; hm = f["hmtx"]
def box(ch):
    n = cm.get(ord(ch)); 
    if n is None: return None
    x = g[n]
    if x.numberOfContours == 0: return None
    return x.xMin, x.yMin, x.xMax, x.yMax, hm[n][0]
def jis(a, b):
    out = []
    for r in range(a, b):
        for c in range(1, 95):
            try: out.append(bytes([r + 0xA0, c + 0xA0]).decode("euc_jp"))
            except UnicodeDecodeError: pass
    return out
small = set("ぁぃぅぇぉっゃゅょゎァィゥェォッャュョヮヵヶ")
groups = {
 "漢字 第1": jis(16, 48), "漢字 第2": jis(48, 85),
 "ひらがな": [c for c in jis(4, 5) if c not in small], "カタカナ": [c for c in jis(5, 6) if c not in small],
 "小さいかな": sorted(small), "大文字": list("ABCDEFGHIJKLMNOPQRSTUVWXYZ"), "小文字": list("abcdefghijklmnopqrstuvwxyz"), "数字": list("0123456789"),
}
for name, chars in groups.items():
    rows = [(c, box(c)) for c in chars]; rows = [(c, b) for c, b in rows if b]
    A = np.array([b for _, b in rows], float)
    cx = (A[:, 0] + A[:, 2]) / 2 - A[:, 4] / 2; cy = (A[:, 1] + A[:, 3]) / 2; w = A[:, 2] - A[:, 0]; h = A[:, 3] - A[:, 1]
    print(f"{name:8} n={len(rows):5} 幅{np.median(w):5.0f} 高さ{np.median(h):5.0f} 横のずれ{np.median(cx):5.0f} (最大{np.abs(cx).max():4.0f}) 縦のまん中{np.median(cy):5.0f} ({np.percentile(cy,1):.0f}…{np.percentile(cy,99):.0f}) 足元{np.median(A[:,1]):5.0f} 上{np.median(A[:,3]):5.0f} 左はみ出し{(A[:,0]<0).sum()} 右はみ出し{(A[:,2]>A[:,4]).sum()}")
    far = sorted(range(len(rows)), key=lambda i: -abs(cx[i]))[:8]; print("     横にずれている:", [(rows[i][0], int(cx[i])) for i in far])
    far = sorted(range(len(rows)), key=lambda i: -abs(cy[i] - np.median(cy)))[:8]; print("     縦にずれている:", [(rows[i][0], int(cy[i] - np.median(cy))) for i in far])
print({k: (f["hhea"].ascent, f["hhea"].descent, f["hhea"].lineGap, f["OS/2"].sTypoAscender, f["OS/2"].sTypoDescender, f["OS/2"].usWinAscent, f["OS/2"].usWinDescent) for k in ["line"]})
for r in f["name"].names:
    if r.nameID in (0, 1, 2, 3, 4, 6, 13, 14): print(r.platformID, r.langID, r.nameID, str(r)[:160])
