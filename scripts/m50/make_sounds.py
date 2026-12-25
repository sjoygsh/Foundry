#!/usr/bin/env python3
"""The belfry's sounds, music and particle textures. Python is a developer tool, never a build input.

    python3 scripts/m50/make_sounds.py [--check]                    the sounds and textures
    python3 scripts/m50/make_sounds.py [--check] --music <scratch>  the music too

With --check nothing is written: the committed files are compared byte for byte. Sounds are 16-bit
mono WAV, each loop meeting itself at its end. The music is encoded by the pinned reference
libvorbis that `scripts/m30/reference.py` builds in <scratch>, so it needs `zig` on PATH and, the
first time, the network; it is played on `scripts/m30/make_court_music.py`'s instruments.

Nothing here reads a clock or `random`: the same script writes the same bytes. Loudness is written
into the files, so the sample plays every one at its own level.
"""
import argparse
import binascii
import math
import os
import struct
import sys
import zlib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
CONTENT = ROOT / "samples/belfry/content"
RATE = 22050
SLOW = 11025  # The sea and the wind have nothing above 4 kHz to lose.
TAU = 2 * math.pi


def wav(samples, rate=RATE):
    data = b"".join(struct.pack("<h", max(-32767, min(32767, int(round(v * 32767))))) for v in samples)
    return (b"RIFF" + struct.pack("<I", 36 + len(data)) + b"WAVEfmt " +
            struct.pack("<IHHIIHH", 16, 1, 1, rate, rate * 2, 2, 16) + b"data" + struct.pack("<I", len(data)) + data)


def noise(seed):
    state = seed & 0xFFFFFFFF
    while True:
        state = (state * 1664525 + 1013904223) & 0xFFFFFFFF
        yield (state >> 8) / float(1 << 23) - 1.0


def level(samples, peak):
    """Scaled to `peak`, and its last 4 ms faded so that no cut clicks."""
    top = max(max(abs(v) for v in samples), 1e-9)
    n, fade = len(samples), max(1, RATE // 250)
    return [v * peak / top * min(1.0, (n - 1 - i) / fade) for i, v in enumerate(samples)]


def burst(seed, ms, alpha, decay, knock=0.0, tone=0.25, high=0.0):
    """Low-passed noise with a knock under it, both decaying. `high` takes the low end away."""
    source, last, slow, out = noise(seed), 0.0, 0.0, []
    n = RATE * ms // 1000
    for i in range(n):
        last += alpha * (next(source) - last)
        slow += 0.08 * (last - slow)
        v = last - high * slow + tone * math.sin(TAU * knock * i / RATE)
        out.append(v * math.exp(-decay * i / n) * min(1.0, i / 20))
    return out


def ring(freqs, ms, decay, start=0.004):
    """Partials as (frequency, level, how much faster it dies)."""
    out = []
    for i in range(RATE * ms // 1000):
        t = i / RATE
        v = sum(a * math.exp(-t * decay * f) * math.sin(TAU * hz * t) for hz, a, f in freqs)
        out.append(v * min(1.0, t / start))
    return out


def mix(*parts):
    """(samples, start in ms, level), added."""
    n = max(len(s) + RATE * at // 1000 for s, at, _ in parts)
    out = [0.0] * n
    for samples, at, gain in parts:
        first = RATE * at // 1000
        for i, v in enumerate(samples):
            out[first + i] += v * gain
    return out


def loop(seed, seconds, rate, alpha, shape, high=0.0):
    """Filtered noise that meets itself: its last half second is crossfaded into its first."""
    n, over = int(seconds * rate), rate // 2
    source, a, b, slow, raw = noise(seed), 0.0, 0.0, 0.0, []
    for _ in range(n + over):
        a += alpha * (next(source) - a)
        b += alpha * (a - b)
        slow += 0.02 * (b - slow)
        raw.append(b - high * slow)
    out = raw[:n]
    for i in range(over):
        w = i / over
        out[i] = raw[i] * math.sqrt(w) + raw[n + i] * math.sqrt(1 - w)
    # `shape` is of the loop's phase, so it has to be the same at 0 and 1.
    out = [v * shape(i / n) for i, v in enumerate(out)]
    top = max(abs(v) for v in out)
    return [v / top for v in out]


def slide(f0, f1, ms, decay):
    out, phase, n = [], 0.0, RATE * ms // 1000
    for i in range(n):
        u = i / n
        phase += TAU * (f0 + (f1 - f0) * u) / RATE
        out.append(math.sin(phase) * math.exp(-decay * u) * min(1.0, i / 60))
    return out


def creak(seed, ms, f0, f1):
    """Wood or rope under load: a rasp whose rate slides."""
    source, out, phase, last, n = noise(seed), [], 0.0, 0.0, RATE * ms // 1000
    for i in range(n):
        u = i / n
        phase += (f0 + (f1 - f0) * u) / RATE
        tooth = math.exp(-14 * (phase % 1))
        last += 0.45 * (next(source) - last)
        out.append(tooth * (0.5 * last + math.sin(TAU * 420 * i / RATE) * 0.5) * math.sin(math.pi * u))
    return out


# The great bell's partials: hum, prime, tierce, quint, nominal and one above.
BELL = [(98, .7, .5), (196, 1, .8), (235, .7, 1), (294, .4, 1.3), (392, .6, 1.8), (588, .3, 3), (784, .15, 5)]


def sounds():
    step = {  # surface: (seed, ms, brightness, decay, knock Hz, knock level, high)
        "stone": (11, 75, .55, 9, 560, .22, .3), "wet": (13, 120, .4, 6, 300, .08, .6),
        "weed": (17, 150, .16, 5, 90, .15, 0), "boards": (19, 100, .3, 8, 170, .7, 0),
        "mussels": (23, 95, .8, 6, 900, .1, .9), "iron": (29, 160, .6, 8, 1240, .5, .5),
    }
    out = {}
    for name, (seed, ms, alpha, decay, knock, tone, high) in step.items():
        out["step_" + name] = wav(level(burst(seed, ms, alpha, decay, knock, tone, high), .28))
        heavy = mix((burst(seed + 100, ms * 2, alpha * .7, decay, knock * .6, tone, high), 0, 1),
                    (burst(seed + 200, 140, .12, 7, 70, .8), 0, .8))
        out["land_" + name] = wav(level(heavy, .42))
    drip = slide(500, 1400, 60, 4)
    out |= {
        "jump": wav(level(burst(31, 130, .2, 5, 0, 0), .2)),
        "rung": wav(level(ring([(410, 1, 1), (1130, .5, 2), (2210, .2, 4)], 170, 22), .26)),
        "grab": wav(level(mix((burst(37, 90, .3, 8, 140, .4), 0, 1), (burst(38, 60, .5, 9), 45, .5)), .34)),
        "pull_up": wav(level(burst(41, 420, .12, 2.5, 0, 0), .22)),
        "let_go": wav(level(burst(43, 110, .22, 7, 0, 0), .2)),
        "scrape": wav(level([v * (.7 + .3 * math.sin(TAU * 23 * i / RATE)) for i, v in enumerate(burst(47, 520, .16, 1.2, 62, .5))], .4)),
        "lift_weight": wav(level(mix((burst(53, 160, .2, 6, 120, .5), 0, 1), (ring([(640, 1, 1), (1530, .4, 2)], 240, 16), 30, .3)), .36)),
        "put_down": wav(level(mix((burst(59, 240, .14, 6, 74, 1), 0, 1), (ring([(600, 1, 1), (1490, .4, 2)], 260, 15), 0, .35)), .5)),
        "fit_weight": wav(level(mix((burst(61, 200, .3, 7, 90, .8), 0, 1), (ring([(392, 1, 1), (784, .5, 1.6), (1180, .3, 2.4)], 1100, 4), 20, .8),
                                    (burst(62, 60, .7, 8, 800, .6), 260, .5)), .55)),
        "lift_start": wav(level(mix((burst(67, 180, .3, 7, 110, .8), 0, 1), (creak(68, 380, 30, 60), 90, .6)), .42)),
        "lift_stop": wav(level(mix((creak(71, 260, 60, 24), 0, .6), (burst(72, 260, .22, 6, 82, 1), 210, 1)), .48)),
        "lift": wav([.3 * v for v in lift_loop()]),
        "sexton_step": wav(level(mix((burst(73, 110, .22, 7, 190, .5), 0, 1), (ring([(2300, 1, 1), (3100, .5, 1)], 90, 40), 35, .08)), .4)),
        "sexton_sees": wav(level(mix((slide(240, 430, 260, 1.5), 0, 1), (slide(238, 420, 260, 1.5), 8, .6)), .45)),
        "sexton_loses": wav(level(mix((slide(260, 170, 420, 1.8), 0, 1), (slide(256, 168, 420, 1.8), 10, .6)), .32)),
        "crab_scatter": wav(level(mix(*[(burst(79 + i, 24, .8, 6, 1500, .4, .9), 38 * i + (i * i * 7) % 19, 1 - .07 * i) for i in range(8)]), .3)),
        "tide_stage": wav(level(mix((slide(70, 48, 2400, 1.4), 0, 1), ([v * math.sin(math.pi * i / 52920) for i, v in enumerate(burst(83, 2400, .06, 1, 0, 0))], 0, 5)), .5)),
        "wade": wav(level(mix((burst(89, 300, .28, 4, 0, 0, .5), 0, 1), (drip, 120, .25), (drip, 210, .15)), .32)),
        "wading": wav([.22 * v for v in loop(97, 3, RATE, .16, lambda u: .55 + .45 * math.sin(TAU * 4 * u) ** 2, .4)]),
        "haul": wav(level(mix((creak(101, 620, 22, 46), 0, 1), (burst(102, 200, .15, 5, 60, .4), 480, .4)), .38)),
        "won": wav(level(mix((ring(BELL, 4200, 1.0), 0, 1), (burst(103, 50, .5, 8, 500, .6), 0, .35)), .85)),
        "caught": wav(level(mix((slide(330, 160, 700, 2), 0, 1), (slide(311, 150, 700, 2), 0, .8), (burst(107, 200, .15, 6, 70, 1), 420, .9)), .5)),
        "drowned": wav(level(mix((slide(180, 60, 1500, 2), 0, .7), (burst(109, 1500, .07, 2, 0, 0), 0, 4),
                                 *[(slide(300 + 60 * i, 700 + 60 * i, 70, 3), 300 + 170 * i, .25) for i in range(5)]), .5)),
        "click": wav(level(burst(113, 25, .6, 6, 1100, .4), .25)),
        "sea": wav([.5 * v for v in loop(127, 8, SLOW, .3, lambda u: .45 + .4 * math.sin(math.pi * 2 * u) ** 2 + .15 * math.sin(TAU * 3 * u))], SLOW),
        "wind": wav([.4 * v for v in loop(131, 7, SLOW, .1, lambda u: .6 + .3 * math.sin(TAU * u) + .1 * math.sin(TAU * 3 * u))], SLOW),
    }
    return {f"sounds/{name}.wav": contents for name, contents in out.items()}


def lift_loop():
    """Two seconds of a windlass: whole turns of every partial, and four knocks a second."""
    rumble, out, n = loop(137, 2, RATE, .05, lambda u: 1), [], 2 * RATE
    for i in range(n):
        t = i / RATE
        knock = math.exp(-26 * (4 * t % 1)) * math.sin(TAU * 180 * t)
        out.append(.45 * rumble[i] + .22 * math.sin(TAU * 55 * t) + .1 * math.sin(TAU * 110 * t) + .4 * knock)
    top = max(abs(v) for v in out)
    return [v / top for v in out]


# --- textures ------------------------------------------------------------------------------------

def png(size, alpha):
    """White, with the shape in alpha: the material and the emitter's curve give the colour."""
    raw = b"".join(b"\0" + b"".join(bytes((255, 255, 255, round(max(0.0, min(1.0, alpha(x, y))) * 255))) for x in range(size)) for y in range(size))
    out = b"\x89PNG\r\n\x1a\n"
    for kind, data in ((b"IHDR", struct.pack(">IIBBBBB", size, size, 8, 6, 0, 0, 0)), (b"IDAT", zlib.compress(raw, 9)), (b"IEND", b"")):
        out += struct.pack(">I", len(data)) + kind + data + struct.pack(">I", binascii.crc32(kind + data) & 0xFFFFFFFF)
    return out


def textures():
    def radius(x, y, size):
        return math.hypot((x + .5) * 2 / size - 1, (y + .5) * 2 / size - 1)

    def soft(x, y):
        r = min(1.0, radius(x, y, 64))
        return 1 - r * r * (3 - 2 * r)

    def drop(x, y):
        return (1 - radius(x, y, 16)) * 3
    return {"effects/puff.png": png(64, soft), "effects/drop.png": png(16, drop)}


# --- music ---------------------------------------------------------------------------------------

def music():
    """80 beats a minute in 4/4, so a bar is three seconds and a beat 36,000 frames."""
    sys.path.insert(0, str(ROOT / "scripts/m30"))
    import make_court_music as m
    m.CHORDS.update({"Bb": (46, (58, 62, 65)), "Gm": (43, (55, 58, 62)), "A": (45, (57, 61, 64))})
    tempo, bar = 80, 3.0

    def bed(track, bars, chords, seed, low):
        """The sea under it: a drone on each bar's root, and a far bell on every fourth."""
        for n in range(bars):
            root, tones = m.CHORDS[chords[n % len(chords)]]
            track.add(n * bar, bar + .4, 0, m.pad(m.hz(root - 12), bar + .4, .002), 0)
            if low:
                for b in range(8):
                    track.add(n * bar + b * .375, .4, 0, m.bass(m.hz(root - 12)), 0)
            elif n % 4 == 0:
                track.add(n * bar, 3, .5 if n % 8 else -.5, m.bell(m.hz(tones[2] + 12), 1.4), 0)

    def piece(name, bars, chords, seed, *, low=False, **what):
        track = m.Track(bars * bar)
        m.play_bars(track, 0, bars, 4, tempo, chords, seed=seed, wrap=0, **what)
        bed(track, bars, chords, seed, low)
        # Each loops or meets the next in a crossfade, so its end is the music carrying on.
        track.finish(peak=.6, tail=0)
        return name, track

    def struck(name, seconds, notes, voice, spacing):
        track = m.Track(seconds)
        for i, note in enumerate(notes):
            track.add(i * spacing, seconds - i * spacing, (i % 3 - 1) * .4, voice(m.hz(note)))
        track.finish(peak=.7, tail=.1)
        return name, track

    still = {"drums": False, "hats": False, "busy": False}
    yield piece("tracks/title", 8, ("Dm", "Bb", "Gm", "A"), 11, melody=False, **still)
    yield piece("tracks/calm_a", 12, ("Dm", "Am", "Bb", "F"), 12, melody=True, **still)
    yield piece("tracks/calm_b", 12, ("Gm", "Dm", "Bb", "A"), 13, melody=False, drums=False, hats=True, busy=False)
    yield piece("tracks/pressed", 8, ("Dm", "Dm", "Gm", "A"), 14, melody=True, drums=True, hats=False, busy=False, low=True)
    yield piece("tracks/chased", 8, ("Dm", "Bb", "Dm", "A"), 15, melody=True, drums=True, hats=True, busy=True, low=True)
    yield struck("stingers/fit", 2.4, (62, 69, 74, 78), lambda f: m.bell(f, 1.0), .1)
    yield struck("stingers/seen", 1.4, (50, 51, 57, 63), lambda f: m.pluck(f, .5), .05)
    yield struck("stingers/won", 5.0, (50, 57, 62, 66, 69, 74, 78, 81), lambda f: m.bell(f, 1.8), .19)
    yield struck("stingers/lost", 3.6, (69, 65, 62, 58, 50, 38), lambda f: m.bell(f, 1.2), .22)


def encoded(scratch):
    sys.path.insert(0, str(ROOT / "scripts/m30"))
    import make_court_music as m
    import reference
    scratch = os.path.abspath(scratch)
    tool = reference.build(scratch)
    out = {}
    for i, (name, track) in enumerate(music()):
        base = os.path.join(scratch, "belfry-" + name.replace("/", "-"))
        m.write_wav(base + ".wav", track)
        reference.encode(tool, base + ".wav", base + ".ogg", 0.2, 0x46500000 + i)
        out[f"music/{name}.ogg"] = Path(base + ".ogg").read_bytes()
    return out


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--check", action="store_true")
    parser.add_argument("--music", metavar="SCRATCH")
    args = parser.parse_args()
    products = {**sounds(), **textures(), **(encoded(args.music) if args.music else {})}
    stale = []
    for name, contents in products.items():
        path = CONTENT / name
        if args.check:
            if not path.exists() or path.read_bytes() != contents:
                stale.append(name)
        else:
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(contents)
    if stale:
        print("stale: " + ", ".join(stale))
        sys.exit(1)
    print(f"{'checked' if args.check else 'wrote'} {len(products)} files, {sum(map(len, products.values()))} bytes")


if __name__ == "__main__":
    main()
