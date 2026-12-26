# -*- coding: utf-8 -*-
# かなの置き場所の直しを nudge.json に書く: ほかの丸いフォントでのまん中の位置(中央値)へ、ずれの 8 割だけ寄せる
import sys, json, numpy as np
from kanapos import table, chars, names
import compose as C
F = sys.argv[2]; me = table(sys.argv[1], chars); oth = [table(f"{F}/{n}.ttf", chars) for n in names]; out = {}
for c in chars:
    o = np.median([t[c] for t in oth if c in t], axis=0); d = np.array(me[c][:2]) - o[:2]
    v = [int(round(-0.8 * x)) if abs(x) > 8 else 0 for x in d]
    if any(v): out[c] = v
for k, b in {**C.VOICED, **C.SEMI}.items():
    if b in out: out[k] = out[b]
for k, b in C.SMALL.items():
    if k not in out and b in out: out[k] = [int(x * 0.75) for x in out[b]]
json.dump(out, open("nudge.json", "w", encoding="utf-8"), ensure_ascii=False, indent=0); print(len(out), {k: out[k] for k in "いつっよとくへレ" if k in out})
