# m4a の入れ物を組み直して、iPhone が音の頭を捨てないようにする。音の中身(AAC のパケット)は変えない。
#
# AAC は、頭に「捨てる分」を付けて作り、その長さをファイルに書いておく決まり。書いていないと、iPhone は 2112 サンプル
# (44 ミリ秒)と決めて捨てる(Apple の技術資料 TN2258)。to_m4a.ps1 が使う Windows の変換は、捨てる分を付けず、長さも書かない。
# そのため「カチッ」「ポン」のような短い音は、いちばん大きい出だしが iPhone で鳴らなかった(1.12.106〜1.12.140)。
# ここで、無音のパケットを頭に 3 つ足して、「頭の 3072 サンプルは捨てる分」と書く。
#
# 使い方: python pack_m4a.py ファイルまたはフォルダ…   (組み直してあるものは、そのままにする)
import os, struct, sys

FRAME = 1024                                # 1 パケットのサンプル数
SILENCE = bytes.fromhex("210001e83d1c")     # ステレオの無音のパケット(AAC-LC)
EXTRA = 3                                   # 頭に足すパケットの数


def box(kind, *parts):
    body = b"".join(parts)
    return struct.pack(">I4s", 8 + len(body), kind.encode("latin1")) + body


def full(kind, version, flags, *parts):
    return box(kind, struct.pack(">I", (version << 24) | flags), *parts)


def find(data, path):
    """箱の (始まり, 中身の始まり, 終わり)。なければ None"""
    lo, hi, start = 0, len(data), 0
    for name in path.split("/"):
        at = lo
        while at + 8 <= hi:
            size, kind = struct.unpack(">I4s", data[at:at + 8])
            head = 8
            if size == 1:
                size, head = struct.unpack(">Q", data[at + 8:at + 16])[0], 16
            if size < head:
                return None
            if kind.decode("latin1") == name:
                start, lo, hi = at, at + head, at + size
                break
            at += size
        else:
            return None
    return start, lo, hi


def read(data):
    """(パケットの一覧, 音の形式の箱, 1 秒のサンプル数)"""
    table = "moov/trak/mdia/minf/stbl/"

    def body(name):
        _, lo, hi = find(data, table + name)
        return data[lo:hi]
    x = body("stsz")
    fixed, count = struct.unpack(">II", x[4:12])
    sizes = [fixed] * count if fixed else struct.unpack(f">{count}I", x[12:12 + 4 * count])
    x = body("stco")
    n = struct.unpack(">I", x[4:8])[0]
    chunks = struct.unpack(f">{n}I", x[8:8 + 4 * n])
    x = body("stsc")
    n = struct.unpack(">I", x[4:8])[0]
    runs = [struct.unpack(">III", x[8 + 12 * i:20 + 12 * i]) for i in range(n)]
    packets = []
    for number, at in enumerate(chunks, 1):
        for _ in range([r[1] for r in runs if r[0] <= number][-1]):
            if len(packets) == count:
                break
            packets.append(data[at:at + sizes[len(packets)]])
            at += sizes[len(packets) - 1]
    if len(packets) != count:
        raise ValueError("パケットの数が合わない")
    start, _, end = find(data, table + "stsd")
    _, lo, _ = find(data, "moov/trak/mdia/mdhd")
    at = lo + (20 if data[lo] else 12)
    return packets, data[start:end], struct.unpack(">I", data[at:at + 4])[0]


def write(packets, form, rate, priming):
    total = FRAME * len(packets)
    valid = total - priming
    matrix = struct.pack(">9I", 0x10000, 0, 0, 0, 0x10000, 0, 0, 0, 0x40000000)
    head = box("ftyp", b"M4A ", struct.pack(">I", 0), b"M4A mp42isom", b"\0" * 4)
    movie = full("mvhd", 0, 0, struct.pack(">IIII", 0, 0, rate, valid), struct.pack(">IHHII", 0x10000, 0x100, 0, 0, 0), matrix,
                 b"\0" * 24, struct.pack(">I", 2))
    track = full("tkhd", 0, 7, struct.pack(">IIIII", 0, 0, 1, 0, valid), b"\0" * 8, struct.pack(">HHHH", 0, 0, 0x100, 0), matrix,
                 struct.pack(">II", 0, 0))
    # 再生するのは、捨てる分のあとから
    edits = box("edts", full("elst", 0, 0, struct.pack(">IIiHH", 1, valid, priming, 1, 0)))
    media = full("mdhd", 0, 0, struct.pack(">IIIIHH", 0, 0, rate, total, 0x55C4, 0))
    handler = full("hdlr", 0, 0, struct.pack(">I4s", 0, b"soun"), b"\0" * 12, b"SoundHandler\0")
    about = full("smhd", 0, 0, b"\0" * 4) + box("dinf", full("dref", 0, 0, struct.pack(">I", 1), full("url ", 0, 1)))
    table = box("stbl", form,
                full("stts", 0, 0, struct.pack(">III", 1, len(packets), FRAME)),
                full("stsc", 0, 0, struct.pack(">IIII", 1, 1, len(packets), 1)),
                full("stsz", 0, 0, struct.pack(">II", 0, len(packets)), struct.pack(f">{len(packets)}I", *map(len, packets))),
                full("stco", 0, 0, struct.pack(">II", 1, len(head) + 8)),
                # 途中から鳴らすときは、1 つ前のパケットから読む(AAC の決まり)
                full("sgpd", 1, 0, b"roll", struct.pack(">IIh", 2, 1, -1)),
                full("sbgp", 0, 0, b"roll", struct.pack(">III", 1, len(packets), 1)))
    # 捨てる分の、もうひとつの書き方(音だけを読む仕組みは、こちらを見る)
    note = " 00000000 %08X %08X %016X" % (priming, 0, valid) + " 00000000" * 8
    item = box("----", full("mean", 0, 0, b"com.apple.iTunes"), full("name", 0, 0, b"iTunSMPB"),
               box("data", struct.pack(">II", 1, 0), note.encode("ascii")))
    tags = box("udta", full("meta", 0, 0, full("hdlr", 0, 0, struct.pack(">I4s4sIIB", 0, b"mdir", b"appl", 0, 0, 0)), box("ilst", item)))
    return (head + box("mdat", *packets)
            + box("moov", movie, box("trak", track, edits, box("mdia", media, handler, box("minf", about, table))), tags))


def pack(data):
    """組み直した中身。もう組み直してあれば None"""
    if find(data, "moov/trak/edts/elst"):
        return None
    packets, form, rate = read(data)
    made = write([SILENCE] * EXTRA + packets, form, rate, EXTRA * FRAME)
    again, _, _ = read(made)
    if again[EXTRA:] != packets:
        raise ValueError("音の中身が変わってしまう")
    return made


def pack_file(path):
    with open(path, "rb") as f:
        made = pack(f.read())
    if made is None:
        return False
    with open(path, "wb") as f:
        f.write(made)
    return True


def main():
    done = kept = 0
    for path in sys.argv[1:]:
        files = [os.path.join(path, n) for n in sorted(os.listdir(path)) if n.endswith(".m4a")] if os.path.isdir(path) else [path]
        for name in files:
            if pack_file(name):
                done += 1
            else:
                kept += 1
    print(f"packed {done}, already packed {kept}")


if __name__ == "__main__":
    main()
