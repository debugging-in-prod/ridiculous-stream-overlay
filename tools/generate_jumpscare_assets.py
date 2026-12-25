#!/usr/bin/env python3
"""Generates every file in assets/jumpscares/ from code (issue #119).

Original work: each picture is drawn from ellipses, polygons, lines and seeded
noise, each sound is summed from oscillators and seeded noise. No photo, sample,
font, model output or other third-party material is read.

Needs Python 3, Pillow and ffmpeg (libvorbis). Run from anywhere:
    python3 tools/generate_jumpscare_assets.py [--images | --sounds]
"""
import array
import math
import random
import subprocess
import sys
from pathlib import Path

from PIL import Image, ImageChops, ImageDraw, ImageEnhance, ImageFilter

OUT = Path(__file__).resolve().parent.parent / "assets" / "jumpscares"
RATE = 48000
TAU = math.tau


# ------------------------------------------------------------------ pictures
def noise(rng, size, cell, contrast=1.0):
    """Smooth grey noise with features about `cell` px wide."""
    n = max(2, size // cell)
    im = Image.frombytes("L", (n, n), rng.randbytes(n * n))
    im = im.resize((size, size), Image.BICUBIC)
    return ImageEnhance.Contrast(im).enhance(contrast)


def blur(im, r):
    return im.filter(ImageFilter.GaussianBlur(r))


def mask(size, draw_fn, r=0.0):
    im = Image.new("L", (size, size), 0)
    draw_fn(ImageDraw.Draw(im))
    return blur(im, r) if r else im


def paint(base, colour, m, strength=1.0):
    if strength != 1.0:
        m = m.point(lambda v: int(v * strength))
    base.paste(colour, (0, 0), m)


def oval(d, cx, cy, rx, ry, fill=255):
    d.ellipse((cx - rx, cy - ry, cx + rx, cy + ry), fill=fill)


def wobbly(rng, cx, cy, rx, ry, jitter, n=48):
    """An ellipse outline with a ragged edge."""
    return [(cx + math.cos(TAU * i / n) * rx * (1 + rng.uniform(-jitter, jitter)),
             cy + math.sin(TAU * i / n) * ry * (1 + rng.uniform(-jitter, jitter))) for i in range(n)]


def head_outline(cx, top, bottom, brow, jaw, n=60):
    """Skull shape: half-width `brow` near the top, tapering to `jaw`."""
    side = []
    for i in range(n + 1):
        t = i / n
        dome = math.sqrt(max(0.0, 1 - (1 - min(t / 0.32, 1.0)) ** 2))
        k = max(0.0, (t - 0.32) / 0.68)
        w = (brow + (jaw - brow) * (k * k * (3 - 2 * k))) * dome
        if t > 0.9:
            w *= math.sqrt(max(0.0, 1 - ((t - 0.9) / 0.1) ** 2)) * 0.6 + 0.4 * (1 - (t - 0.9) / 0.1)
        side.append((w, top + (bottom - top) * t))
    return [(cx - w, y) for w, y in side] + [(cx + w, y) for w, y in reversed(side)]


def teeth(rng, d, cx, y, half, count, length, down, fill):
    """A bowed row of crooked spikes."""
    step = 2 * half / count
    for i in range(count):
        x = cx - half + step * (i + 0.5)
        k = 1 - ((x - cx) / half) ** 2
        base = y - (24 * k if down else -24 * k)
        tip = length * rng.uniform(0.6, 1.25) * (0.5 + 0.5 * k)
        w = step * rng.uniform(0.40, 0.52)
        lean = rng.uniform(-8, 8)
        d.polygon([(x - w, base), (x + w, base),
                   (x + lean + 2, base + (tip if down else -tip)), (x + lean - 2, base + (tip if down else -tip))], fill=fill)


def gravescreamer():
    s = 1024
    rng = random.Random(1191)
    cx = s // 2
    im = Image.new("RGB", (s, s), (0, 0, 0))
    # Hair: hundreds of black-grey strands behind the head.
    hair = Image.new("L", (s, s), 0)
    d = ImageDraw.Draw(hair)
    for _ in range(420):
        a = rng.uniform(-1, 1)
        x0, y0 = cx + a * 250, 60 + abs(a) * 200 + rng.uniform(-30, 30)
        pts = [(x0, y0)]
        for k in range(1, 9):
            pts.append((x0 + a * 24 * k + rng.uniform(-14, 14), y0 + k * rng.uniform(70, 110)))
        d.line(pts, fill=rng.randint(24, 105), width=rng.randint(1, 4), joint="curve")
    paint(im, (120, 128, 135), blur(hair, 0.8))
    # Skin: a bone-white head, darkened towards the edge, mottled.
    outline = head_outline(cx, 70, 985, 292, 178)
    head = mask(s, lambda d: d.polygon(outline, fill=255), 5)
    paint(im, (214, 217, 206), head)
    inner = blur(mask(s, lambda d: d.polygon(head_outline(cx, 135, 950, 212, 118), fill=255)), 58)
    paint(im, (26, 22, 25), ImageChops.multiply(head, ImageChops.invert(inner)), 0.92)
    blotch = ImageChops.multiply(noise(rng, s, 34, 2.2), noise(rng, s, 9, 1.8))
    paint(im, (62, 44, 46), ImageChops.multiply(head, blotch), 0.85)
    # Hollow cheeks, brow furrows and nose cavity.
    paint(im, (18, 10, 13), mask(s, lambda d: (oval(d, cx - 205, 600, 58, 170), oval(d, cx + 205, 600, 58, 170)), 28), 0.9)
    d = ImageDraw.Draw(im)
    folds = Image.new("L", (s, s), 0)
    fd = ImageDraw.Draw(folds)
    for i in range(7):
        for side in (-1, 1):
            fd.line([(cx + side * (18 + i * 5), 175 + i * 27), (cx + side * (90 + i * 6), 150 + i * 26),
                     (cx + side * 200, 190 + i * 21)], fill=210, width=6, joint="curve")
            fd.arc((cx + side * 150 - 130, 470 + i * 16, cx + side * 150 + 130, 900 + i * 12),
                   180 if side < 0 else 280, 260 if side < 0 else 360, fill=150, width=5)
    paint(im, (24, 14, 16), ImageChops.multiply(blur(folds, 3), head), 0.8)
    for side in (-1, 1):
        d.polygon([(cx + side * 7, 432), (cx + side * 34, 508), (cx + side * 9, 520)], fill=(4, 2, 3))
    # Eye sockets, slanted, with small burning irises.
    for side in (-1, 1):
        ex, ey = cx + side * 122, 345
        sock = wobbly(rng, ex, ey, 92, 78, 0.07)
        paint(im, (20, 6, 8), mask(s, lambda d: oval(d, ex, ey, 118, 104), 22), 0.95)
        paint(im, (0, 0, 0), mask(s, lambda d: d.polygon(sock, fill=255), 4))
        paint(im, (170, 10, 4), mask(s, lambda d: oval(d, ex - side * 6, ey + 4, 34, 34), 15), 0.9)
        d.ellipse((ex - side * 6 - 17, ey - 13, ex - side * 6 + 17, ey + 21), fill=(255, 232, 190))
        d.ellipse((ex - side * 6 - 4, ey - 2, ex - side * 6 + 4, ey + 10), fill=(0, 0, 0))
        for _ in range(9):  # black tears
            x = ex + rng.uniform(-62, 62)
            y = ey + 52
            pts = [(x, y)]
            while y < ey + rng.uniform(120, 340):
                y += 22
                x += rng.uniform(-5, 5)
                pts.append((x, y))
            d.line(pts, fill=(8, 3, 4), width=rng.randint(2, 7), joint="curve")
    # The mouth: far too tall, a dark red throat, two rows of crooked teeth.
    jaw = wobbly(rng, cx, 742, 142, 212, 0.035)
    paint(im, (52, 8, 10), mask(s, lambda d: oval(d, cx, 742, 166, 236), 13))
    gape = mask(s, lambda d: d.polygon(jaw, fill=255), 2)
    paint(im, (0, 0, 0), gape)
    paint(im, (110, 6, 6), ImageChops.multiply(gape, mask(s, lambda d: oval(d, cx, 800, 74, 100), 34)), 0.8)
    row = Image.new("RGB", (s, s), (0, 0, 0))
    rm = Image.new("L", (s, s), 0)
    r1, r2 = random.Random(7), random.Random(7)
    for tgt, r, f in ((ImageDraw.Draw(row), r1, (226, 214, 176)), (ImageDraw.Draw(rm), r2, 255)):
        teeth(r, tgt, cx, 592, 112, 11, 92, True, f)
        teeth(r, tgt, cx, 900, 100, 10, 80, False, f)
    im.paste(row, (0, 0), ImageChops.multiply(blur(rm, 1), gape))
    # Cracks across the skin.
    cr = Image.new("L", (s, s), 0)
    cd = ImageDraw.Draw(cr)
    for _ in range(26):
        x, y = cx + rng.uniform(-240, 240), rng.uniform(110, 640)
        a = rng.uniform(0, TAU)
        for _ in range(rng.randint(5, 12)):
            a += rng.uniform(-0.7, 0.7)
            nx, ny = x + math.cos(a) * 17, y + math.sin(a) * 17
            cd.line((x, y, nx, ny), fill=220, width=rng.randint(1, 3))
            x, y = nx, ny
    paint(im, (12, 4, 6), ImageChops.multiply(cr, head), 0.75)
    im = ImageEnhance.Contrast(im).enhance(1.45)
    grain = noise(rng, s, 1).point(lambda v: 205 + v * 50 // 255)
    im = ImageChops.multiply(im, Image.merge("RGB", (grain,) * 3))
    alpha = blur(mask(s, lambda d: d.rounded_rectangle((70, 40, s - 70, s - 20), 330, fill=255)), 24)
    im.putalpha(ImageChops.lighter(ImageChops.multiply(alpha, blur(hair, 3).point(lambda v: min(255, v * 4))), head))
    im.save(OUT / "gravescreamer.png", optimize=True)


def lurker():
    """Two registered layers: the face (empty sockets) and its eyes, so the
    eyes can open first, alone in the dark, and blink."""
    s = 1024
    rng = random.Random(1192)
    cx = s // 2
    face = Image.new("RGB", (s, s), (6, 8, 10))
    head = blur(mask(s, lambda d: d.polygon(head_outline(cx, 90, 960, 235, 118), fill=255)), 20)
    paint(face, (128, 138, 140), head)
    # Light only on the centre: brow, cheekbones and chin; the rest sinks away.
    lit = blur(mask(s, lambda d: d.polygon(head_outline(cx, 190, 900, 128, 62), fill=255)), 62)
    paint(face, (10, 13, 16), ImageChops.multiply(head, ImageChops.invert(lit)), 0.93)
    paint(face, (28, 34, 38), ImageChops.multiply(head, noise(rng, s, 48, 1.8)), 0.6)
    d = ImageDraw.Draw(face)
    # Sockets, far too large and slightly uneven.
    for side, ry in ((-1, 92), (1, 104)):
        paint(face, (2, 3, 4), mask(s, lambda d: oval(d, cx + side * 98, 410, 74, ry), 17))
    # Barely a nose; a closed smile, much too wide, stitched by thin creases.
    paint(face, (22, 26, 30), mask(s, lambda d: (oval(d, cx - 15, 580, 7, 15), oval(d, cx + 15, 580, 7, 15)), 4))
    smile = Image.new("L", (s, s), 0)
    sd = ImageDraw.Draw(smile)
    pts = [(cx - 172 + i * 344 / 40, 672 + 62 * (1 - ((i - 20) / 20) ** 2) + rng.uniform(-1.5, 1.5)) for i in range(41)]
    sd.line(pts, fill=255, width=9, joint="curve")
    for i in range(2, 39, 2):
        x, y = pts[i]
        sd.line((x + rng.uniform(-3, 3), y - rng.uniform(9, 24), x + rng.uniform(-3, 3), y + rng.uniform(9, 24)), fill=175, width=3)
    paint(face, (3, 3, 4), blur(smile, 1.8))
    # Long vertical smears, as if seen through wet glass.
    streak = Image.frombytes("L", (256, 4), rng.randbytes(1024)).resize((s, s), Image.BICUBIC)
    paint(face, (8, 11, 13), ImageChops.multiply(head, streak), 0.45)
    face = blur(face, 1.6)
    face.putalpha(blur(head, 14))
    face.save(OUT / "lurker_face.png", optimize=True)

    eyes = Image.new("RGBA", (s, s), (196, 214, 206, 0))
    a = Image.new("L", (s, s), 0)
    for side in (-1, 1):
        ex = cx + side * 98
        a = ImageChops.lighter(a, mask(s, lambda d: oval(d, ex, 410, 30, 30, 95), 15))
        a = ImageChops.lighter(a, mask(s, lambda d: oval(d, ex, 410, 15, 15), 2))
        a.paste(0, (0, 0), mask(s, lambda d: oval(d, ex, 410, 4, 4), 1))
    eyes.putalpha(a)
    eyes.save(OUT / "lurker_eyes.png", optimize=True)


def shade():
    """Darkness that closes in: opaque edges, thinner middle (alpha only)."""
    w, h = 480, 270
    rng = random.Random(1193)
    px = bytearray()
    for y in range(h):
        for x in range(w):
            u, v = (x + 0.5) / w * 2 - 1, (y + 0.5) / h * 2 - 1
            r = min(1.0, math.hypot(u, v) / 1.15)
            k = r * r * (3 - 2 * r)
            px.append(max(0, min(255, int(255 * (0.66 + 0.33 * k) + rng.uniform(-1.5, 1.5)))))
    im = Image.new("RGBA", (w, h), (2, 3, 5, 0))
    im.putalpha(Image.frombytes("L", (w, h), bytes(px)))
    im.save(OUT / "lurker_shade.png", optimize=True)


# -------------------------------------------------------------------- sounds
def smooth(a, b, x):
    k = max(0.0, min(1.0, (x - a) / (b - a)))
    return k * k * (3 - 2 * k)


class Band:
    """Two-pole band-pass (state variable filter)."""

    def __init__(self, q):
        self.lo = self.bp = 0.0
        self.damp = 1.0 / q

    def step(self, x, hz):
        f = 2 * math.sin(math.pi * min(hz, RATE / 7) / RATE)
        self.lo += f * self.bp
        self.bp += f * (x - self.lo - self.damp * self.bp)
        return self.bp


def write_ogg(name, left, right, quality):
    pcm = array.array("h")
    for l, r in zip(left, right):
        pcm.append(int(max(-1.0, min(1.0, l)) * 32767))
        pcm.append(int(max(-1.0, min(1.0, r)) * 32767))
    if sys.byteorder == "big":
        pcm.byteswap()
    subprocess.run(["ffmpeg", "-hide_banner", "-loglevel", "error", "-y", "-f", "s16le", "-ar", str(RATE), "-ac", "2",
                    "-i", "-", "-map_metadata", "-1", "-fflags", "+bitexact", "-flags:a", "+bitexact",
                    "-c:a", "libvorbis", "-q:a", str(quality), str(OUT / name)], input=pcm.tobytes(), check=True)


def gravescreamer_sound():
    """1.4 s: a sub-bass slam under a pack of rasping, detuned shrieks."""
    n = int(1.4 * RATE)
    chans = []
    for ch in range(2):
        rng = random.Random(2191 + ch)
        voices = [[f * rng.uniform(0.985, 1.015), rng.uniform(0, TAU), rng.uniform(5.5, 9.0), rng.uniform(0, TAU)]
                  for f in (620, 877, 1171, 1660, 2350)]
        f1, f2, f3 = Band(5), Band(6), Band(4)
        sub = 0.0
        wob = 0.0
        out = []
        for i in range(n):
            t = i / RATE
            wob += (rng.uniform(-1, 1) - wob) * 0.02  # slow random jitter = rasp
            rise = 0.72 + 0.38 * smooth(0.0, 0.10, t) - 0.22 * smooth(0.55, 1.3, t)
            raw = 0.0
            for v in voices:
                hz = v[0] * rise * (1 + 0.035 * math.sin(TAU * v[2] * t + v[3]) + 0.10 * wob)
                v[1] = (v[1] + TAU * hz / RATE) % TAU
                raw += (v[1] / math.pi - 1) * 0.5 + 0.4 * math.sin(v[1])
            breath = rng.uniform(-1, 1)
            src = raw * (0.72 + 0.28 * math.sin(TAU * 71 * t)) + breath * 0.45
            x = f1.step(src, 1150 * rise) + 0.95 * f2.step(src, 2750 * rise) + 0.6 * f3.step(src, 4300)
            sub += TAU * (38 + 95 * math.exp(-t * 14)) / RATE
            slam = math.sin(sub) * math.exp(-t * 4.0) * 2.0 + breath * math.exp(-t * 45) * 2.5
            env = smooth(0.0, 0.006, t) * (1 - smooth(1.25, 1.4, t))
            out.append(math.tanh((x * 0.85 + slam) * 0.8) * env * 0.72)
        chans.append(out)
    write_ogg("gravescreamer.ogg", *chans, 5)


def lurker_sound():
    """7.8 s: beating low drone, a far-off glassy cluster, wordless static
    whispers that wander between the ears; everything stops for the stare."""
    n = int(7.8 * RATE)
    # Whisper syllables: (start, length, pan, formant). Noise only, no speech.
    rs = random.Random(2193)
    breaths = []
    t0 = 1.5
    while t0 < 6.0:
        ln = rs.uniform(0.10, 0.34)
        breaths.append((t0, ln, rs.uniform(-0.9, 0.9), rs.uniform(900, 2600)))
        t0 += ln * rs.uniform(0.7, 1.5) + (rs.uniform(0.25, 0.6) if rs.random() < 0.25 else 0)
    chans = []
    for ch in range(2):
        rng = random.Random(3191 + ch)
        side = -1 if ch == 0 else 1
        w1, w2 = Band(4), Band(5)
        rumble = 0.0
        crackle = 0.0
        out = []
        for i in range(n):
            t = i / RATE
            wh = rng.uniform(-1, 1)
            # The drone sinks by about a semitone, so it never settles.
            bend = t - 0.004 * t * t
            drone = (math.sin(TAU * 55 * bend) + 0.9 * math.sin(TAU * 58.3 * bend + ch)
                     + 0.55 * math.sin(TAU * 110.8 * bend) + 0.4 * math.sin(TAU * 155.6 * bend + ch * 2))
            drone *= 0.8 + 0.2 * math.sin(TAU * 0.31 * t + ch)
            glass = sum(math.sin(TAU * f * t + 0.8 * math.sin(TAU * 0.23 * t + f + ch)) for f in (1244.5, 1318.5, 1396.9))
            rumble += (wh - rumble) * 0.008
            if rng.random() < 0.0011:
                crackle = rng.uniform(-1, 1)
            crackle *= 0.86
            wenv = 0.0
            form = 1500.0
            for b0, ln, pan, fm in breaths:
                if b0 <= t < b0 + ln:
                    k = math.sin(math.pi * (t - b0) / ln)
                    e = k * k * (0.55 + 0.45 * pan * side)
                    if e > wenv:
                        wenv, form = e, fm
            whisper = (w1.step(wh, form) + 0.7 * w2.step(wh, form * 2.1)) * wenv
            swell = smooth(0.0, 2.2, t) * (0.6 + 0.4 * smooth(2.5, 6.2, t))
            cut = 1 - smooth(6.22, 6.3, t)
            # The stare (6.3 s on): near silence, one low heartbeat pair.
            heart = sum(math.sin(TAU * 47 * (t - h)) * math.exp(-(t - h) * 13) * smooth(h, h + 0.012, t)
                        for h in (6.45, 6.68) if t >= h)
            x = (0.115 * drone + 0.020 * glass * smooth(2.6, 6.2, t) + 1.4 * rumble + 0.10 * crackle) * swell * cut
            x += 0.23 * whisper * (0.5 + 0.5 * smooth(1.5, 6.0, t)) * cut
            x += 0.42 * heart + 0.004 * wh * (1 - smooth(6.9, 7.3, t))
            out.append(math.tanh(x) * 0.8 * (1 - smooth(7.3, 7.6, t)))
        chans.append(out)
    write_ogg("lurker.ogg", *chans, 4)


if __name__ == "__main__":
    OUT.mkdir(parents=True, exist_ok=True)
    if "--sounds" not in sys.argv:
        gravescreamer()
        lurker()
        shade()
    if "--images" not in sys.argv:
        gravescreamer_sound()
        lurker_sound()
