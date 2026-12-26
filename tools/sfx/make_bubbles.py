# 泡の音(ぷくっ・ぽこぽこ・しゅわしゅわ など)を計算だけで作る。録音した音や、ほかの人の音は使わない。
# 使い方: python make_bubbles.py 出力フォルダ   → <id>_1.wav(48kHz ステレオ)。そのあと process_sfx.py → to_m4a.ps1
#
# 水の中の泡は、大きさで決まる高さの音がすぐに小さくなりながら、水面に近づくほど高くなる。
# それを「すばやく上がって消える 1 音」として作り、数・高さ・間隔を変えて並べる。
import os, sys, wave
import numpy as np

SR = 48000


def seconds(n):
    return np.arange(int(n * SR)) / SR


def bubble(f0, f1, length, rise=0.4, decay=5.2, body=0.13, wet=0.05, rng=None):
    """泡 1 つ。f0 → f1(Hz)へ、長さの前から rise の割合までで上がる。最後には -45dB くらいまで小さくなる"""
    t = seconds(length)
    n = len(t)
    u = np.clip(t / (length * rise), 0, 1)
    f = f0 * (f1 / f0) ** (u * u * (3 - 2 * u))            # なめらかに上がる
    ph = 2 * np.pi * np.cumsum(f) / SR
    attack = min(int(0.003 * SR), n // 3)
    env = np.exp(-decay * t / length)
    env[:attack] *= 0.5 - 0.5 * np.cos(np.pi * np.arange(attack) / attack)
    tail = min(int(0.006 * SR), n // 2)
    env[-tail:] *= 0.5 + 0.5 * np.cos(np.pi * np.arange(tail) / tail)
    # 倍音を少し足して丸い音に。頭だけ、水のはねる短い音を混ぜる
    x = np.sin(ph) + body * np.sin(2 * ph) * np.exp(-9 * t / length) + 0.04 * np.sin(3 * ph) * np.exp(-14 * t / length)
    if wet and rng is not None:
        z = rng.standard_normal(n)
        z = np.convolve(z, np.hanning(9) / np.hanning(9).sum(), "same") * np.exp(-t / 0.0035)
        x = x + wet * z
    return x * env


class Mix:
    def __init__(self, length):
        self.x = np.zeros((2, int(length * SR)))

    def add(self, y, at, gain=1.0, pan=0.0):
        """pan: -1(左)〜 1(右)。左右の大きさのほかに、ごくわずかな時間の差も付ける"""
        i = int(at * SR)
        a = (pan + 1) * np.pi / 4
        for c, g in ((0, np.cos(a)), (1, np.sin(a))):
            j = i + int(max(0, pan if c == 0 else -pan) * 0.00035 * SR)
            n = min(len(y), self.x.shape[1] - j)
            if n > 0 and j >= 0:
                self.x[c, j:j + n] += y[:n] * g * gain

    def room(self, amount=0.10):
        """小さな部屋くらいの短い響き"""
        src = self.x.copy()
        for ms, g, swap in ((11.3, 0.9, 0), (17.9, 0.7, 1), (26.1, 0.5, 0), (37.7, 0.34, 1), (52.3, 0.2, 0)):
            d = int(ms / 1000 * SR)
            y = src[::-1] if swap else src
            self.x[:, d:] += amount * g * y[:, :-d]
        return self


def soft(x, cut):
    """高い所をなだらかに落とす(1 次のローパス × 2)"""
    k = 1 - np.exp(-2 * np.pi * cut / SR)
    spec = np.fft.rfft(x, axis=-1)
    w = 2 * np.pi * np.fft.rfftfreq(x.shape[-1], 1 / SR) / SR
    h = k / (1 - (1 - k) * np.exp(-1j * w))
    return np.fft.irfft(spec * h * h, x.shape[-1], axis=-1)


def chime(f, length, rng):
    t = seconds(length)
    env = np.exp(-5.5 * t / length) * np.minimum(1, t / 0.002)
    return (np.sin(2 * np.pi * f * t) + 0.28 * np.sin(2 * np.pi * 2.76 * f * t) * np.exp(-11 * t / length)) * env


def stream(m, rng, start, end, gap, low, high, length, gain=1.0, spread=0.7, grow=None):
    """不ぞろいな間隔で泡を並べる。grow(0〜1 の位置) で大きさを、low/high は (始め, 終わり) も指定できる"""
    t = start
    while t < end:
        p = (t - start) / max(1e-9, end - start)
        lo = low if np.isscalar(low) else low[0] + (low[1] - low[0]) * p
        hi = high if np.isscalar(high) else high[0] + (high[1] - high[0]) * p
        k = 2 ** rng.uniform(-0.22, 0.22)
        ln = rng.uniform(*length)
        g = gain * rng.uniform(0.55, 1.0) * (grow(p) if grow else 1)
        m.add(bubble(lo * k, hi * k, ln, rng=rng), t, g, rng.uniform(-spread, spread))
        a, b = gap if np.isscalar(gap[0]) else (gap[0][0] + (gap[1][0] - gap[0][0]) * p, gap[0][1] + (gap[1][1] - gap[0][1]) * p)
        t += rng.uniform(a, b)


# ---------------------------------------------------------------- 音ひとつずつ

def bubble_puku(r):            # ぷくっ: 字幕が出た瞬間に 1 回
    m = Mix(0.42); m.add(bubble(460, 930, 0.115, rng=r), 0.004); return m.room(0.10)

def bubble_poko(r):            # ぽこっ: 低めで丸い
    m = Mix(0.50); m.add(bubble(255, 560, 0.150, rise=0.36, body=0.2, rng=r), 0.004); return m.room(0.10)

def bubble_petit(r):           # ぷちっ: 小さな泡
    m = Mix(0.30); m.add(bubble(900, 1750, 0.060, wet=0.07, rng=r), 0.004); return m.room(0.09)

def bubble_powan(r):           # ぽわん: ゆっくりふくらむ
    t = seconds(0.36); m = Mix(0.75)
    y = bubble(300, 820, 0.36, rise=0.72, decay=3.6, body=0.17, rng=r)
    m.add(y * (1 + 0.16 * np.sin(2 * np.pi * 13 * t) * np.clip((t - 0.13) / 0.1, 0, 1)), 0.004); return m.room(0.14)

def bubble_double(r):          # ぽこぽこっ(2 つ)
    m = Mix(0.60); m.add(bubble(400, 790, 0.100, rng=r), 0.004, 0.9, -0.2); m.add(bubble(540, 1080, 0.105, rng=r), 0.130, 1.0, 0.2); return m.room()

def bubble_triple(r):          # ぽこぽこぽこ(3 つ。だんだん高く)
    m = Mix(0.78)
    for i, (a, b) in enumerate(((380, 740), (480, 940), (620, 1220))): m.add(bubble(a, b, 0.098, rng=r), 0.004 + 0.135 * i, 0.86 + 0.07 * i, (-0.3, 0.0, 0.3)[i])
    return m.room()

LETTER_STEP = 0.1              # 文字に合わせる音の間隔(秒)。アプリの CaptionSound.letterStep と同じにする

def bubble_letters(r):         # 文字に合わせてぽこぽこ: 0.1 秒おきに 40 回。高さを少しずつ変えて、機械的にしない
    m = Mix(40 * LETTER_STEP + 0.05)
    steps = [0, 4, 7, 4, 9, 7, 4, 2, 5, 9, 7, 12, 9, 7, 5, 4]
    for i in range(40):
        k = 2 ** ((steps[i % len(steps)] + r.uniform(-0.4, 0.4)) / 12 * 0.62)
        m.add(bubble(560 * k, 1010 * k, 0.062, rng=r), i * LETTER_STEP + 0.002, r.uniform(0.8, 1.0), 0.35 * (-1) ** i)
    return m

def bubble_pukupuku(r):        # ぷくぷく: 不ぞろいに続く
    m = Mix(1.9); stream(m, r, 0.004, 1.55, (0.085, 0.19), 400, 820, (0.075, 0.115)); return m.room()

def bubble_bukubuku(r):        # ぶくぶく: 低くて多い(水の中)
    m = Mix(2.4)
    stream(m, r, 0.004, 2.0, (0.028, 0.085), 170, 360, (0.10, 0.19), 0.8)
    stream(m, r, 0.02, 2.0, (0.05, 0.13), 420, 760, (0.05, 0.09), 0.42)
    m.x = soft(m.x, 3200); return m.room(0.16)

def bubble_rise(r):            # 泡がのぼる: だんだん高く、細かく
    m = Mix(1.75); stream(m, r, 0.004, 1.4, ((0.13, 0.15), (0.045, 0.06)), (260, 1050), (540, 2050), (0.055, 0.10), 1.0, 0.6, lambda p: 1 - 0.35 * p); return m.room()

def burst(r):
    t = seconds(0.055); z = r.standard_normal(len(t))
    z = z - np.convolve(z, np.hanning(41) / np.hanning(41).sum(), "same")
    return z * np.exp(-t / 0.0045) * 0.55 + np.sin(2 * np.pi * np.cumsum(2900 * np.exp(-t / 0.018) + 900) / SR) * np.exp(-t / 0.008) * 0.8

def bubble_pachin(r):          # ぱちん: シャボン玉が割れる
    m = Mix(0.32); m.add(burst(r), 0.004); return m.room(0.12)

def bubble_soap(r):            # シャボン玉: ふわっと上がって、ぱちん
    m = Mix(2.1); t = seconds(1.35)
    f = 620 + 520 * (t / 1.35) ** 1.4 + 26 * np.sin(2 * np.pi * 5.4 * t)
    m.add(np.sin(2 * np.pi * np.cumsum(f) / SR) * np.sin(np.pi * np.clip(t / 1.35, 0, 1)) ** 1.3 * 0.42, 0.004, 1.0, -0.15)
    stream(m, r, 0.12, 1.25, (0.11, 0.24), (620, 980), (1150, 1750), (0.05, 0.08), 0.42, 0.8)
    m.add(burst(r), 1.42, 1.0, 0.25); return m.room(0.18)

def bubble_soda(r):            # しゅわしゅわ: 炭酸の細かい泡
    m = Mix(2.6); n = m.x.shape[1]; t = np.arange(n) / SR
    env = np.minimum(1, t / 0.05) * np.exp(-t / 1.15)
    for _ in range(1500):
        at = 2.3 * r.random() ** 1.5
        f = 2 ** r.uniform(np.log2(2100), np.log2(8200)); ln = r.uniform(0.004, 0.016)
        m.add(bubble(f, f * r.uniform(1.05, 1.35), ln, decay=4.2, body=0, wet=0), at, r.uniform(0.12, 0.6) * np.exp(-at / 1.3), r.uniform(-0.9, 0.9))
    hiss = r.standard_normal((2, n)); hiss -= soft(hiss, 3600)
    m.x += 0.055 * soft(hiss, 9000) * env
    stream(m, r, 0.01, 0.55, (0.05, 0.11), 700, 1500, (0.04, 0.07), 0.55); return m

def bubble_kirakira(r):        # 泡のきらめき: 泡と小さな鈴
    m = Mix(2.0); notes = [1318.5, 1568.0, 1760.0, 2093.0, 2637.0, 3136.0]
    for i, f in enumerate(notes):
        at = 0.004 + 0.105 * i
        m.add(bubble(f * 0.36, f * 0.72, 0.085, rng=r), at, 0.85, (-0.5, 0.5)[i % 2]); m.add(chime(f, 0.95, r), at + 0.03, 0.34, (0.5, -0.5)[i % 2])
    return m.room(0.2)

def bubble_wipe(r):            # 泡で切り替え: いっせいに上がって抜ける
    m = Mix(1.5)
    stream(m, r, 0.004, 0.95, ((0.05, 0.07), (0.016, 0.024)), (300, 900), (620, 1900), (0.05, 0.10), 0.9, 0.9, lambda p: 0.35 + 0.65 * np.sin(np.pi * min(1, p * 1.05)) ** 0.8)
    n = m.x.shape[1]; t = np.arange(n) / SR; z = r.standard_normal((2, n))
    m.x += 0.12 * (soft(z, 2600) - soft(z, 500)) * np.exp(-((t - 0.62) / 0.26) ** 2)
    m.add(bubble(620, 1500, 0.11, rng=r), 1.0, 0.9); return m.room(0.14)

def bubble_bed(r):             # 泡がずっと続く: BGM の後ろに小さく敷く。終わりと頭がつながる
    length = 24.0; tail = 0.4; m = Mix(length + tail)
    t = 0.0
    while t < length - 0.02:
        k = 2 ** r.uniform(-0.25, 0.25); a = 350 if r.random() < 0.72 else 520
        m.add(bubble(a * k, a * 1.86 * k, r.uniform(0.075, 0.115), rng=r), t, r.uniform(0.45, 1.0), r.uniform(-0.75, 0.75)); t += r.uniform(0.13, 0.27)
    m.room(0.12)
    k = int(tail * SR); n = int(length * SR)
    m.x[:, :k] += m.x[:, n:n + k]; m.x = m.x[:, :n]; return m


ALL = [bubble_puku, bubble_poko, bubble_petit, bubble_powan, bubble_double, bubble_triple, bubble_letters, bubble_pukupuku, bubble_bukubuku,
       bubble_rise, bubble_pachin, bubble_soap, bubble_soda, bubble_kirakira, bubble_wipe, bubble_bed]


def main():
    out = sys.argv[1]; os.makedirs(out, exist_ok=True)
    for i, make in enumerate(ALL):
        x = make(np.random.default_rng(20261226 + i)).x
        x = x / np.abs(x).max() * 0.7
        with wave.open(os.path.join(out, make.__name__ + "_1.wav"), "wb") as w:
            w.setnchannels(2); w.setsampwidth(2); w.setframerate(SR); w.writeframes((x.T * 32767).round().astype("<i2").tobytes())
        print(f"{make.__name__:18s} {x.shape[1] / SR:5.2f}s")


if __name__ == "__main__":
    main()
