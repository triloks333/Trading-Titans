"""Builds the Trading Titans notification sounds from scratch (no samples).

Every sound is synthesised here, so they are ours to ship. They share one mallet
and bell voice and one key (D major), which is what makes them sound related.

    python scripts/sounds/make_notification_sounds.py [preview_dir]

Needs numpy and ffmpeg. Writes app/android/app/src/main/res/raw/*.ogg, plus
.mp3 copies in preview_dir when given.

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
        for name, (y, loud) in SOUNDS.items():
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
