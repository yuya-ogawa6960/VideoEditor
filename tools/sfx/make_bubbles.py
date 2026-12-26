# 泡の音(ぷくっ・ぽこぽこ・しゅわしゅわ など)を計算だけで作る。録音した音や、ほかの人の音は使わない。
# 使い方: python make_bubbles.py 出力フォルダ   → <id>_1.wav(48kHz ステレオ)。そのあと process_sfx.py → to_m4a.ps1
#
# 水の中の泡は、大きさで決まる高さの音が、水面に近づくにつれて少しだけ高くなりながら、すぐに消える。
# 録音した水滴を測ると、上がり幅は 2〜3 割、大きさは 10〜30 ミリ秒で 1/e になる。それに合わせて作る。
# (前の版は 1 オクターブも上がり、響きを 5 回重ねていたので、電子音のように聞こえていた)
import os, sys, wave
import numpy as np

SR = 48000


def seconds(n):
    return np.arange(int(n * SR)) / SR


def bubble(f0, length, lift=1.28, start=0.0045, body=0.16, air=0.01, fall=5.0, rng=None):
    """泡 1 つ。f0(Hz)から lift 倍までなめらかに上がりながら消える。
    start: 音が出きるまでの秒、body: 丸みを付ける倍音、air: 頭にごくわずかに混ぜる息のような音、fall: 消える速さ(大きいほど短い)"""
    t = seconds(length); n = len(t)
    u = np.clip(t / (length * 0.5), 0, 1)
    f = f0 * (1 + (lift - 1) * (u * u * (3 - 2 * u) + 0.12 * np.clip(t / length - 0.5, 0, 1)))
    ph = 2 * np.pi * np.cumsum(f) / SR
    env = np.exp(-fall * t / length)
    a = min(int(start * SR), n // 3)
    env[:a] *= 0.5 - 0.5 * np.cos(np.pi * np.arange(a) / a)
    tail = min(int(0.010 * SR), n // 2)
    env[-tail:] *= 0.5 + 0.5 * np.cos(np.pi * np.arange(tail) / tail)
    # 倍音は本体より先に消す(残ると電子音に聞こえる)
    early = np.exp(-0.8 * fall * t / length)
    x = (np.sin(ph) + body * np.sin(2 * ph) * early + 0.27 * body * np.sin(3 * ph) * early ** 2) * env
    if air and rng is not None:
        z = np.convolve(rng.standard_normal(n), np.hanning(13) / np.hanning(13).sum(), "same")
        x = x + air * z * np.exp(-t / 0.0016)
    return x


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

    def room(self, amount=0.05):
        """泡がいくつも続く音をなじませる、ごく短いやわらかな響き(1 つだけの音には付けない)"""
        r = np.random.default_rng(7); t = seconds(0.11)
        for c in range(2):
            tail = r.standard_normal(len(t)) * np.exp(-t / 0.024) * np.clip(t / 0.006, 0, 1)
            tail = soft(tail, 1500); tail /= np.sqrt((tail ** 2).sum())
            n = self.x.shape[1] + len(tail)
            self.x[c] += amount * np.fft.irfft(np.fft.rfft(self.x[c], n) * np.fft.rfft(tail, n), n)[:self.x.shape[1]]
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


def stream(m, rng, start, end, gap, pitch, length, gain=1.0, spread=0.7, grow=None):
    """不ぞろいな間隔で泡を並べる。grow(0〜1 の位置) で大きさを、pitch と gap は (始め, 終わり) も指定できる"""
    t = start
    while t < end:
        p = (t - start) / max(1e-9, end - start)
        f = pitch if np.isscalar(pitch) else pitch[0] + (pitch[1] - pitch[0]) * p
        g = gain * rng.uniform(0.55, 1.0) * (grow(p) if grow else 1)
        m.add(bubble(f * 2 ** rng.uniform(-0.3, 0.3), rng.uniform(*length), lift=rng.uniform(1.18, 1.36), rng=rng), t, g, rng.uniform(-spread, spread))
        a, b = gap if np.isscalar(gap[0]) else (gap[0][0] + (gap[1][0] - gap[0][0]) * p, gap[0][1] + (gap[1][1] - gap[0][1]) * p)
        t += rng.uniform(a, b)


# ---------------------------------------------------------------- 音ひとつずつ

def bubble_puku(r):            # ぷくっ: 字幕が出た瞬間に 1 回
    m = Mix(0.30); m.add(bubble(370, 0.092, rng=r), 0.004); return m

def bubble_poko(r):            # ぽこっ: 低めで丸い
    m = Mix(0.34); m.add(bubble(285, 0.128, start=0.0055, body=0.26, air=0.006, rng=r), 0.004); return m

def bubble_petit(r):           # ぷちっ: 小さな泡
    m = Mix(0.22); m.add(bubble(610, 0.044, lift=1.21, start=0.002, body=0.09, air=0.02, rng=r), 0.004); return m

def bubble_powan(r):           # ぽわん: ゆっくりふくらむ
    t = seconds(0.36); m = Mix(0.60)
    y = bubble(265, 0.36, lift=1.62, start=0.020, body=0.22, air=0, fall=4.2, rng=r)
    m.add(y * (1 + 0.14 * np.sin(2 * np.pi * 11 * t) * np.clip((t - 0.12) / 0.1, 0, 1)), 0.004); return m

def bubble_double(r):          # ぽこぽこっ(2 つ)
    m = Mix(0.45); m.add(bubble(300, 0.105, body=0.22, rng=r), 0.004, 0.9, -0.2); m.add(bubble(390, 0.105, body=0.18, rng=r), 0.130, 1.0, 0.2); return m

def bubble_triple(r):          # ぽこぽこぽこ(3 つ。だんだん高く)
    m = Mix(0.60)
    for i, f in enumerate((290, 365, 460)): m.add(bubble(f, 0.100, body=0.20, rng=r), 0.004 + 0.135 * i, 0.86 + 0.07 * i, (-0.3, 0.0, 0.3)[i])
    return m

LETTER_STEP = 0.1              # 文字に合わせる音の間隔(秒)。アプリの CaptionSound.letterStep と同じにする

def bubble_letters(r):         # 文字に合わせてぽこぽこ: 0.1 秒おきに 40 回。高さを少しずつ変えて、機械的にしない
    m = Mix(40 * LETTER_STEP + 0.05)
    steps = [0, 4, 7, 4, 9, 7, 4, 2, 5, 9, 7, 12, 9, 7, 5, 4]
    for i in range(40):
        k = 2 ** ((steps[i % len(steps)] + r.uniform(-0.4, 0.4)) / 12 * 0.5)
        m.add(bubble(400 * k, 0.062, lift=1.24, start=0.003, body=0.14, rng=r), i * LETTER_STEP + 0.002, r.uniform(0.8, 1.0), 0.35 * (-1) ** i)
    return m

def bubble_pukupuku(r):        # ぷくぷく: 不ぞろいに続く
    m = Mix(1.9); stream(m, r, 0.004, 1.55, (0.085, 0.19), 350, (0.075, 0.110)); return m.room()

def bubble_bukubuku(r):        # ぶくぶく: 低くて多い(水の中)
    m = Mix(2.4)
    stream(m, r, 0.004, 2.0, (0.030, 0.085), 175, (0.10, 0.18), 0.8)
    stream(m, r, 0.02, 2.0, (0.05, 0.13), 370, (0.05, 0.09), 0.5)
    m.x = soft(m.x, 3200); return m.room(0.09)

def bubble_rise(r):            # 泡がのぼる: だんだん高く、細かく
    m = Mix(1.75); stream(m, r, 0.004, 1.4, ((0.13, 0.15), (0.045, 0.06)), (240, 820), (0.055, 0.10), 1.0, 0.6, lambda p: 1 - 0.35 * p); return m.room()

def burst(r):
    t = seconds(0.055); z = r.standard_normal(len(t))
    z = z - np.convolve(z, np.hanning(41) / np.hanning(41).sum(), "same")
    z = soft(z, 5200)
    return z * np.exp(-t / 0.0045) * 0.8 + np.sin(2 * np.pi * np.cumsum(1500 * np.exp(-t / 0.012) + 620) / SR) * np.exp(-t / 0.008) * np.minimum(1, t / 0.0008) * 0.8

def bubble_pachin(r):          # ぱちん: シャボン玉が割れる
    m = Mix(0.22); m.add(burst(r), 0.004); return m

def bubble_soap(r):            # シャボン玉: ふわっと上がって、ぱちん
    m = Mix(1.8); t = seconds(1.35)
    f = 440 + 360 * (t / 1.35) ** 1.4 + 18 * np.sin(2 * np.pi * 5.4 * t)
    m.add(np.sin(2 * np.pi * np.cumsum(f) / SR) * np.sin(np.pi * np.clip(t / 1.35, 0, 1)) ** 1.3 * 0.36, 0.004, 1.0, -0.15)
    stream(m, r, 0.12, 1.25, (0.11, 0.24), (420, 700), (0.05, 0.08), 0.5, 0.8)
    m.add(burst(r), 1.42, 1.0, 0.25); return m.room(0.10)

def bubble_soda(r):            # しゅわしゅわ: 炭酸の細かい泡
    m = Mix(2.6); n = m.x.shape[1]; t = np.arange(n) / SR
    env = np.minimum(1, t / 0.05) * np.exp(-t / 1.15)
    for _ in range(1500):
        at = 2.3 * r.random() ** 1.5
        f = 2 ** r.uniform(np.log2(1900), np.log2(6800)); ln = r.uniform(0.004, 0.016)
        m.add(bubble(f, ln, lift=r.uniform(1.05, 1.3), start=0.0007, body=0, air=0, fall=4.2), at, r.uniform(0.12, 0.6) * np.exp(-at / 1.3), r.uniform(-0.9, 0.9))
    hiss = r.standard_normal((2, n)); hiss -= soft(hiss, 3600)
    m.x += 0.05 * soft(hiss, 7000) * env
    stream(m, r, 0.012, 0.55, (0.05, 0.11), 560, (0.04, 0.07), 0.6); return m

def bubble_kirakira(r):        # 泡のきらめき: 泡と小さな鈴
    m = Mix(2.0); notes = [987.8, 1174.7, 1318.5, 1568.0, 1975.5, 2349.3]
    for i, f in enumerate(notes):
        at = 0.004 + 0.105 * i
        m.add(bubble(f * 0.33, 0.085, rng=r), at, 0.9, (-0.5, 0.5)[i % 2]); m.add(chime(f, 0.95, r), at + 0.03, 0.30, (0.5, -0.5)[i % 2])
    return m.room(0.10)

def bubble_wipe(r):            # 泡で切り替え: いっせいに上がって抜ける
    m = Mix(1.5)
    stream(m, r, 0.004, 0.95, ((0.05, 0.07), (0.016, 0.024)), (260, 720), (0.05, 0.10), 0.9, 0.9, lambda p: 0.35 + 0.65 * np.sin(np.pi * min(1, p * 1.05)) ** 0.8)
    n = m.x.shape[1]; t = np.arange(n) / SR; z = r.standard_normal((2, n))
    m.x += 0.10 * (soft(z, 2200) - soft(z, 450)) * np.exp(-((t - 0.62) / 0.26) ** 2)
    m.add(bubble(430, 0.11, rng=r), 1.0, 0.9); return m.room(0.07)

def bubble_bed(r):             # 泡がずっと続く: BGM の後ろに小さく敷く。終わりと頭がつながる
    length = 24.0; tail = 0.4; m = Mix(length + tail)
    t = 0.0
    while t < length - 0.02:
        f = (300 if r.random() < 0.72 else 440) * 2 ** r.uniform(-0.25, 0.25)
        m.add(bubble(f, r.uniform(0.075, 0.115), lift=r.uniform(1.18, 1.36), rng=r), t, r.uniform(0.45, 1.0), r.uniform(-0.75, 0.75)); t += r.uniform(0.13, 0.27)
    m.room(0.06)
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
