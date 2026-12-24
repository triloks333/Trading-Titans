"""Builds the Trading Titans notification sounds from scratch (no samples).

Every sound is synthesised here, so they are ours to ship. They share one mallet
and bell voice and one key (D major), which is what makes them sound related.

    python scripts/sounds/make_notification_sounds.py [preview_dir]

Needs numpy and ffmpeg. Writes app/android/app/src/main/res/raw/*.ogg, plus
.mp3 copies in preview_dir when given.

SOUNDS are the alerts' own sounds. LIBRARY is what people can pick instead, in
Settings > Notification sounds; app/lib/core/notification_sound_library.dart names
and groups them, and a test checks the two lists agree.

Changing how a sound SOUNDS under the same file name is safe. Renaming a file is
not: an Android channel keeps the file name it was created with.
"""
import subprocess
import sys
import tempfile
import wave
from pathlib import Path

import numpy as np

SR = 44100
OUT = Path(__file__).resolve().parents[2] / "app/android/app/src/main/res/raw"
NOTES = {n: i for i, n in enumerate("C C# D D# E F F# G G# A A# B".split())}


def hz(note):
    return 440.0 * 2 ** ((NOTES[note[:-1]] + 12 * (int(note[-1]) + 1) - 69) / 12)


def bell(note, length=0.9, decay=5.0, bright=1.0):
    """Mallet hit on glass: a sine, a soft FM strike and two quiet partials."""
    f, t = hz(note), np.arange(int(SR * length)) / SR
    strike = 1.6 * bright * np.exp(-t * 22)
    y = np.sin(2 * np.pi * f * t + strike * np.sin(2 * np.pi * 3.0 * f * t)) * np.exp(-t * decay)
    y += 0.22 * bright * np.sin(2 * np.pi * 2.0 * f * t) * np.exp(-t * decay * 1.8)
    y += 0.07 * bright * np.sin(2 * np.pi * 4.07 * f * t) * np.exp(-t * decay * 4)
    return y * np.minimum(1, t / 0.003)


def wood(note, length=0.45, decay=13.0):
    """Soft, dark marimba for the calmer sounds."""
    f, t = hz(note), np.arange(int(SR * length)) / SR
    y = np.sin(2 * np.pi * f * t) * np.exp(-t * decay)
    y += 0.35 * np.sin(2 * np.pi * 2 * f * t) * np.exp(-t * decay * 1.6)
    y += 0.18 * np.sin(2 * np.pi * 3.9 * f * t) * np.exp(-t * decay * 4)
    return y * np.minimum(1, t / 0.004)


def pop(f0, f1, length=0.13):
    """A bubble: a short upward glide."""
    t = np.arange(int(SR * length)) / SR
    f = f0 + (f1 - f0) * (t / length) ** 0.6
    env = np.minimum(1, t / 0.004) * np.exp(-t * 16) * np.minimum(1, (length - t) / 0.02)
    p = 2 * np.pi * np.cumsum(f) / SR
    return (np.sin(p) + 0.2 * np.sin(2 * p)) * env


def mix(*parts, length):
    """parts: (start seconds, gain, samples). Adds a short, quiet room tail."""
    y = np.zeros(int(SR * length))
    for start, gain, s in parts:
        i = int(SR * start)
        s = s[: len(y) - i]
        y[i : i + len(s)] += gain * s
    dry = y.copy()
    for delay, gain in ((0.031, 0.16), (0.053, 0.11), (0.089, 0.07)):
        d = int(SR * delay)
        y[d:] += gain * dry[:-d]
    fade = int(SR * 0.08)
    y[-fade:] *= np.linspace(1, 0, fade)
    return y


# name -> (samples, loudness). Loudness is RMS over the loudest 100 ms.
SOUNDS = {
    # Rising D-A-D: "done". The signature sound.
    "order_executed": (mix((0, .8, bell("D5")), (.10, .9, bell("A5")), (.20, 1, bell("D6", 1.0)), length=1.25), .20),
    # Two even taps: "noted, waiting".
    "order_pending": (mix((0, .9, wood("A4")), (.17, .8, wood("A4")), length=.70), .16),
    # Falls and stops: "did not go through", without alarm.
    "order_failed": (mix((0, 1, wood("A4", .5, 9)), (.16, 1, wood("F4", .7, 7)), length=.95), .19),
    # Quick bright double ring: "look now".
    "price_alert": (mix(*[(s, g, bell(n, .7, 7, 1.2)) for s, g, n in
                             ((0, .8, "A5"), (.08, 1, "E6"), (.30, .8, "A5"), (.38, 1, "E6"))], length=1.10), .20),
    # Two knocks and a drop: "careful". Kept above 400 Hz, which phone speakers need.
    "risk_alert": (mix((0, .9, wood("D5")), (.13, .9, wood("D5")), (.26, 1, wood("A#4", .8, 6)), length=1.05), .19),
    # Two bubbles.
    "chat": (mix((0, .8, pop(480, 760)), (.10, 1, pop(640, 1080)), length=.36), .17),
    # A bubble answered by two soft notes: chat, but warmer.
    "friends_chat": (mix((0, .8, pop(480, 760)), (.11, .9, bell("F#5", .5, 9, .4)), (.22, 1, bell("A5", .6, 8, .4)), length=.75), .17),
    # Short fanfare into a D major chord.
    "league": (mix((0, .8, bell("A4", .4, 9)), (.11, .8, bell("A4", .4, 9)), (.22, .8, bell("D5", 1.1, 4)),
                      (.22, .7, bell("F#5", 1.1, 4)), (.22, .8, bell("A5", 1.1, 4)), length=1.40), .20),
    # Climbing sparkle.
    "reward": (mix(*[(.07 * i, .7 + .08 * i, bell(n, .9, 6, .8)) for i, n in
                        enumerate(("D5", "F#5", "A5", "D6", "F#6"))], length=1.25), .19),
    # Gentle ding-dong.
    "news": (mix((0, .9, bell("A5", .9, 5, .5)), (.20, .9, bell("F#5", 1.0, 4.5, .5)), length=1.20), .16),
    # First two notes of the signature.
    "broadcast": (mix((0, .85, bell("D5", .8, 6, .6)), (.12, 1, bell("A5", .9, 5, .6)), length=1.00), .17),
}


def tone(freq, length, decay=6.0, shape="sine", attack=.004):
    """A plain oscillator. [freq] is a note, a number, or one value per sample."""
    n = int(SR * length)
    t = np.arange(n) / SR
    f = np.broadcast_to(hz(freq) if isinstance(freq, str) else freq, n)
    p = 2 * np.pi * np.cumsum(f) / SR
    # Few harmonics, so nothing folds back above the hearing range.
    odd = {"sine": [(1, 1)], "square": [(k, 1 / k) for k in (1, 3, 5, 7)],
           "saw": [(k, 1 / k) for k in range(1, 9)]}[shape]
    y = sum(g * np.sin(k * p) for k, g in odd)
    return y * np.minimum(1, t / attack) * np.exp(-t * decay) * np.minimum(1, (length - t) / .015)


def glide(f0, f1, length, curve=1.0):
    return f0 + (f1 - f0) * np.linspace(0, 1, int(SR * length)) ** curve


def pluck(note, length=1.2, damp=.996):
    """A plucked string (Karplus-Strong)."""
    period = int(SR / hz(note))
    buf = np.random.default_rng(period).uniform(-1, 1, period)
    buf = (buf + np.roll(buf, 1) + np.roll(buf, 2)) / 3
    y = np.zeros(int(SR * length))
    for i in range(len(y)):
        j = i % period
        y[i] = buf[j]
        buf[j] = damp * .5 * (buf[j] + buf[(j + 1) % period])
    return y


def metal(f, length, decay, partials=(1, 2.0, 2.76, 3.76, 5.4), seed=0):
    """Struck metal: partials that are not whole multiples, high ones dying first."""
    t = np.arange(int(SR * length)) / SR
    y = sum(np.sin(2 * np.pi * f * r * t + seed + i) * np.exp(-t * decay * (1 + .6 * i)) / (1 + .7 * i)
            for i, r in enumerate(partials))
    return y * np.minimum(1, t / .002)


def noise(length, decay, low=300, high=6000, seed=1):
    """A band of noise: clicks, brushes and drum skins."""
    n = int(SR * length)
    spec = np.fft.rfft(np.random.default_rng(seed).normal(size=n))
    f = np.fft.rfftfreq(n, 1 / SR)
    spec[(f < low) | (f > high)] = 0
    y = np.fft.irfft(spec, n)
    t = np.arange(n) / SR
    return y / np.abs(y).max() * np.exp(-t * decay) * np.minimum(1, t / .001)


def drum(f0=190, length=.5):
    n = int(SR * length)
    f = 90 + (f0 - 90) * np.exp(-np.arange(n) / SR * 18)
    y = tone(f * 1.6, length, 8, attack=.002)
    y[: int(SR * .05)] += .5 * noise(.05, 60, 300, 3500)
    return y


def brass(note, length, decay=2.5):
    return tone(note, length, decay, "saw", attack=.03)


def pad(note, length):
    """A slow swell."""
    t = np.arange(int(SR * length)) / SR
    y = np.sin(2 * np.pi * hz(note) * t) + .4 * np.sin(2 * np.pi * hz(note) * 1.004 * t) + .15 * np.sin(4 * np.pi * hz(note) * t)
    return y * np.sin(np.pi * np.minimum(1, t / length)) ** 1.2


def run(notes, step, voice, gain=.9):
    return [(i * step, gain, voice(n)) for i, n in enumerate(notes)]


def coin(at=0.0, up=0):
    lift = 2 ** (up / 12)
    return [(at, .6, tone(988 * lift, .08, 5, "square")), (at + .075, .7, tone(1319 * lift, .5, 8, "square"))]


# name -> (samples, loudness). The file names are stored by phones: never rename one.
LIBRARY = {
    # Bells
    "lib_bell_opening": (mix(*[(i * .16, 1, metal(740, 1.4, 4)) for i in range(6)], length=2.4), .19),
    "lib_bell_temple": (mix((0, 1, metal(392, 3.0, 1.6, (1, 2.4, 3.0, 4.5))), length=3.0), .20),
    "lib_bell_tiny": (mix((0, 1, metal(2100, .9, 7)), length=.9), .13),
    "lib_bell_bicycle": (mix(*[(s, 1, metal(1680, .7, 8, (1, 1.51, 2.1))) for s in (0, .07, .30, .37)], length=1.1), .15),
    "lib_bell_wind_chime": (mix(*[(s, g, metal(hz(n), 1.6, 4, (1, 2.76, 5.4))) for s, g, n in
                                  ((0, .7, "A5"), (.13, .9, "E6"), (.21, .6, "F#6"), (.40, .8, "B5"), (.62, .7, "D6"))], length=2.2), .15),
    "lib_bell_doorbell": (mix((0, 1, metal(659, 1.3, 3.5, (1, 2, 3))), (.42, 1, metal(523, 1.6, 3, (1, 2, 3))), length=2.0), .18),
    "lib_bell_glass": (mix((0, 1, bell("E6", 1.4, 4, .4)), (.05, .4, bell("B6", 1.2, 5, .3)), length=1.5), .14),
    # Calm
    "lib_calm_marimba": (mix(*run(("D5", "F#5", "A5"), .13, wood), length=.95), .18),
    "lib_calm_kalimba": (mix(*run(("A4", "D5", "E5", "A5"), .15, lambda n: bell(n, .9, 7, .35)), length=1.4), .17),
    "lib_calm_harp": (mix(*run(("D4", "F#4", "A4", "D5", "F#5", "A5"), .07, pluck), length=1.8), .18),
    "lib_calm_guitar": (mix(*run(("A4", "C#5", "E5"), .02, lambda n: pluck(n, 1.4)), length=1.5), .18),
    "lib_calm_dawn": (mix((0, .8, pad("D4", 2.2)), (.2, .7, pad("A4", 2.0)), (.5, .6, pad("F#5", 1.9)), length=2.6), .15),
    "lib_calm_drop": (mix((0, 1, pop(520, 1250, .16)), length=.5), .17),
    "lib_calm_stream": (mix(*[(s, g, pop(a, b)) for s, g, a, b in
                              ((0, .7, 420, 700), (.09, .9, 560, 980), (.21, .7, 480, 820), (.29, 1, 700, 1240))], length=.7), .17),
    # Money
    "lib_money_coin": (mix(*coin(), length=.65), .13),
    "lib_money_coins": (mix(*coin(), *coin(.14, 2), *coin(.28, 4), length=1.0), .13),
    "lib_money_cash_register": (mix((0, .8, noise(.06, 50, 800, 7000)), (.09, .7, noise(.09, 35, 500, 5000, 2)),
                                    (.20, 1, metal(1568, 1.3, 4)), (.20, .7, metal(2093, 1.2, 5)), length=1.5), .17),
    "lib_money_ticker": (mix(*[(s, 1, noise(.035, 120, 1500, 6000, i)) for i, s in enumerate((0, .07, .14, .28, .35, .49))], length=.75), .12),
    "lib_money_rally": (mix(*run(("D5", "E5", "F#5", "A5", "D6"), .085, lambda n: tone(n, .30, 9, "square")), length=.9), .13),
    "lib_money_dip": (mix(*run(("A5", "F#5", "E5", "D5"), .10, lambda n: tone(n, .30, 9, "square")), length=.85), .13),
    "lib_money_vault": (mix((0, 1, drum(240)), (.02, .5, metal(330, .8, 7)), (.32, .9, metal(494, 1.0, 6)), length=1.3), .19),
    # Digital
    "lib_digital_blip": (mix((0, 1, tone("A5", .10, 10)), (.12, 1, tone("E6", .16, 12)), length=.4), .16),
    "lib_digital_level_up": (mix(*run(("G4", "C5", "E5", "G5", "C6"), .075, lambda n: tone(n, .22, 7, "square")), length=.85), .13),
    "lib_digital_power_up": (mix((0, 1, tone(glide(300, 1500, .5, 1.6), .5, 1, "square")), length=.65), .12),
    "lib_digital_laser": (mix((0, 1, tone(glide(2200, 380, .22, .5), .22, 6, "saw")), (.18, .8, tone(glide(2200, 380, .22, .5), .22, 6, "saw")), length=.55), .13),
    "lib_digital_sonar": (mix((0, 1, tone(1047, 1.4, 3)), (.55, .3, tone(1047, 1.0, 4)), length=1.7), .16),
    "lib_digital_radar": (mix(*[(i * .22, 1, tone(glide(1100, 1500, .12), .12, 5)) for i in range(4)], length=.95), .15),
    "lib_digital_morse": (mix(*[(s, 1, tone(880, d, .5)) for s, d in ((0, .22), (.29, .22))], length=.65), .14),
    "lib_digital_robot": (mix(*[(i * .08, 1, tone(f, .07, 2, "square")) for i, f in enumerate((660, 990, 740, 1320, 880))], length=.55), .12),
    # Bold
    "lib_bold_fanfare": (mix((0, .8, brass("D4", .16)), (.17, .8, brass("D4", .16)), (.34, .8, brass("A4", .9)),
                             (.34, .7, brass("D5", .9)), (.34, .6, brass("F#5", .9)), length=1.4), .19),
    "lib_bold_gong": (mix((0, 1, metal(262, 3.2, 1.3, (1, 1.48, 2.1, 2.67, 3.4, 4.3))), length=3.2), .21),
    "lib_bold_drums": (mix((0, 1, drum()), (.16, .8, drum()), (.32, 1, drum(260)), (.48, 1, drum(260)), length=1.1), .21),
    "lib_bold_alarm": (mix(*[(i * .15, 1, tone((1175, 880)[i % 2], .14, 1, "square")) for i in range(8)], length=1.3), .15),
    "lib_bold_horn": (mix((0, 1, brass("A3", .9, 1)), (0, .8, brass("E4", .9, 1)), length=1.0), .19),
    "lib_bold_victory": (mix(*run(("D5", "D5", "D5"), .11, lambda n: brass(n, .10)), (.34, 1, brass("G5", .30)),
                             (.62, .9, brass("F#5", .14)), (.78, 1, brass("A5", .9)), length=1.8), .18),
    # Short
    "lib_short_tick": (mix((0, 1, noise(.03, 140, 2000, 8000)), length=.2), .12),
    "lib_short_tap": (mix((0, 1, wood("A5", .2, 25)), length=.3), .17),
    "lib_short_pop": (mix((0, 1, pop(400, 900, .09)), length=.25), .17),
    "lib_short_knock": (mix((0, 1, wood("E4", .2, 28)), (.14, 1, wood("E4", .2, 28)), length=.45), .20),
    "lib_short_ping": (mix((0, 1, tone("D6", .5, 11)), length=.55), .15),
}


def level(y, target):
    n = SR // 10
    loudest = max(np.sqrt(np.mean(y[i : i + n] ** 2)) for i in range(0, len(y) - n, n // 4))
    y = y * target / loudest
    peak = np.abs(y).max()
    return y * min(1, 0.89 / peak)


def main():
    preview = Path(sys.argv[1]) if len(sys.argv) > 1 else None
    OUT.mkdir(parents=True, exist_ok=True)
    if preview:
        preview.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as tmp:
        for name, (y, loud) in (SOUNDS | LIBRARY).items():
            wav = f"{tmp}/{name}.wav"
            with wave.open(wav, "wb") as w:
                w.setnchannels(1)
                w.setsampwidth(2)
                w.setframerate(SR)
                w.writeframes((level(y, loud) * 32767).astype("<i2").tobytes())
            ff = ["ffmpeg", "-y", "-loglevel", "error", "-i", wav, "-map_metadata", "-1"]
            subprocess.run([*ff, "-c:a", "libvorbis", "-q:a", "5", "-bitexact", str(OUT / f"{name}.ogg")], check=True)
            if preview:
                subprocess.run([*ff, "-q:a", "2", str(preview / f"{name}.mp3")], check=True)


if __name__ == "__main__":
    main()
