# ぷにまるポップ(VM Punimaru)の作り方

`Sources/Resources/Fonts/VMPunimaru-Regular.ttf` を作り直すためのスクリプト。

- ひらがな・カタカナ・英数字・記号: 線の骨組み(`hira.py` `kata.py` `latin.py` `hand.py`)から一から描く。
- 漢字など: Dela Gothic One(SIL Open Font License 1.1)の形を、太く丸く作り直す(`shape.py` `post.py`)。
- 文字数: 9,017(常用漢字 2,136 字、JIS 第 1・第 2 水準の全部を含む)。

## 手順

Python 3 と `numpy` `opencv-python` `fonttools` が要る。このフォルダに `DelaGothicOne-Regular.ttf` を写してから、順に動かす
(9 は同時に動かす数。途中の `*.pkl` は git に入れない)。

```
python -X utf8 build.py kanji.pkl ALL base 9        # 漢字などを丸く作り直す
python -X utf8 build.py own.pkl ALL own 9           # かな・英数字・記号を描く
python -X utf8 post.py final.pkl kanji.pkl 9        # とがった所を取り、線をなめらかにする
python -X utf8 post.py own2.pkl own.pkl 9
python -X utf8 claws.py claws.pkl kanji.pkl 9       # 木へん・のぎへんの、つめのような先を丸くする
python -X utf8 joins.py joins.pkl kanji.pkl 9       # 丸くした先を、縦の線になめらかにつなげる
python -X utf8 assemble.py final.pkl,joins.pkl,own2.pkl VMPunimaru-Regular.ttf
python -X utf8 verify.py VMPunimaru-Regular.ttf     # 足りない字・消えた線・つぶれたすき間を探す
python -X utf8 align.py VMPunimaru-Regular.ttf      # 大きさと位置のそろい方を調べる
```

かなの位置の直し(`nudge.json`)は、ふつうの丸ゴシックと比べて `nudge.py` で決めた値。
