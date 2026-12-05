#!/usr/bin/env python3
"""Draw the ESPN Revival tweak logo.

The ScoreCenter 3.2 app icon is a maroon-to-red square with an LED score panel
on it. This draws the tweak's own mark in that language -- a dot board spelling
**SC**, a dot heart beneath it, the same oxblood field and the same faint
diagonal hatch the app's background uses -- with no type on it at all: no ESPN
wordmark (the tweak is not ESPN) and no caption of its own.

The letters are drawn from hand-set dot matrices, not sampled from a font: a
nine-dot-tall face reads as a scoreboard at 60 px, where a downsampled
typeface turns to mush.

Run from this directory:

    python3 make_logo.py

Writes logo-1024.png plus the sizes an icon needs. Pillow only: the board is a
genuine dot grid lit cell by cell, not a texture.
"""

import os

from PIL import Image, ImageDraw, ImageFilter, ImageFont

HERE = os.path.dirname(os.path.abspath(__file__))
SIZE = 1024


TOP = (52, 7, 9)        # oxblood, top edge
MID = (156, 15, 18)     # the red the icon glows to
BOTTOM = (88, 7, 9)
DOT_ON = (255, 231, 232)
DOT_OFF = (92, 17, 19)

# Each glyph is a 5x7 scoreboard bitmap, doubled before it is lit so its
# strokes are two dots wide and stay on the grid: "1" lit, "0" an unlit dot,
# " " no dot at all.
GLYPHS = {
    "S": ["01111",
          "11000",
          "11000",
          "01110",
          "00111",
          "00011",
          "11110"],
    "C": ["01111",
          "11110",
          "11100",
          "11100",
          "11100",
          "11110",
          "01111"],
}

# The heart under the initials: this is a revival, and the board has room for
# it. Twelve dots wide, ten tall, on the same pitch as the letters.
HEART = [" 1111  1111 ",
         "111111111111",
         "111111111111",
         "111111111111",
         "111111111111",
         " 1111111111 ",
         "  11111111  ",
         "   111111   ",
         "    1111    ",
         "     11     "]


def vertical_gradient(size, top, mid, bottom):
    strip = Image.new("RGB", (1, size))
    px = strip.load()
    for y in range(size):
        t = y / (size - 1)
        if t < 0.5:
            k = t / 0.5
            c = tuple(int(top[i] + (mid[i] - top[i]) * k) for i in range(3))
        else:
            k = (t - 0.5) / 0.5
            c = tuple(int(mid[i] + (bottom[i] - mid[i]) * k) for i in range(3))
        px[0, y] = c
    return strip.resize((size, size), Image.BICUBIC)


def glow(size, center, radius, strength):
    layer = Image.new("L", (size, size), 0)
    d = ImageDraw.Draw(layer)
    steps = 60
    cx, cy = center
    for i in range(steps, 0, -1):
        r = radius * i / steps
        d.ellipse([cx - r, cy - r, cx + r, cy + r], fill=int(strength * (1 - i / steps) ** 1.7))
    return layer.filter(ImageFilter.GaussianBlur(size // 32))


def font(path, size, index=0):
    try:
        return ImageFont.truetype(path, size, index=index)
    except OSError:
        return ImageFont.load_default()


def light(base, matrix, pitch, ox, oy, blur=0.22, on=95):
    """Light a dot board: `matrix` rows of "1", "0" and " " on `pitch`.

    `ox` and `oy` are the top-left corner of the grid, so a caller can put two
    boards on one pitch and have their dots land on the same lattice.
    """
    rows = len(matrix)
    cols = max(len(row) for row in matrix)
    r = pitch * 0.40

    lit = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))
    lit_d = ImageDraw.Draw(lit)
    off = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))
    off_d = ImageDraw.Draw(off)
    halo = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))
    halo_d = ImageDraw.Draw(halo)

    for row in range(rows):
        for col in range(cols):
            state = matrix[row][col] if col < len(matrix[row]) else " "
            if state == " ":
                continue
            cx = ox + col * pitch + pitch / 2
            cy = oy + row * pitch + pitch / 2
            if state == "1":
                halo_d.ellipse([cx - r * 1.35, cy - r * 1.35, cx + r * 1.35, cy + r * 1.35],
                               fill=DOT_ON + (on,))
                lit_d.ellipse([cx - r, cy - r, cx + r, cy + r], fill=DOT_ON + (255,))
            else:
                off_d.ellipse([cx - r, cy - r, cx + r, cy + r], fill=DOT_OFF + (135,))

    base.alpha_composite(off)
    base.alpha_composite(halo.filter(ImageFilter.GaussianBlur(pitch * blur)))
    base.alpha_composite(lit)


def expand(matrix, k=2):
    """Repeat every dot k times on both axes: one matrix cell becomes k x k."""
    out = []
    for row in matrix:
        wide = "".join(ch * k for ch in row)
        for _ in range(k):
            out.append(wide)
    return out


def board(base, text, ox, oy, pitch, gap=2):
    """The initials side by side on one pane, so both share a single pitch."""
    glyphs = [expand(GLYPHS[ch]) for ch in text if ch in GLYPHS]
    if not glyphs:
        return
    rows = len(glyphs[0])
    blank = "0" * gap
    joined = [blank.join(g[row] for g in glyphs) for row in range(rows)]
    light(base, joined, pitch, ox, oy, blur=0.20)


def pane(text, gap=2):
    """The initials as one dot matrix, ready to measure or to light."""
    glyphs = [expand(GLYPHS[ch]) for ch in text if ch in GLYPHS]
    if not glyphs:
        return []
    blank = "0" * gap
    return [blank.join(g[row] for g in glyphs) for row in range(len(glyphs[0]))]


def lit_centroid(matrix):
    """The mean column of the lit dots, kept for reference when tuning."""
    total = 0.0
    count = 0
    for row in matrix:
        for col, state in enumerate(row):
            if state == "1":
                total += col + 0.5
                count += 1
    return (total / count) if count else 0.0


def pane_ox(matrix, pitch):
    """The x that puts a board on the canvas centre line.

    Measured on the board's own width, not on a guessed one: the pane is as
    wide as its matrix, so the mark's outer edges end up equally far from the
    centre line.
    """
    return (SIZE - len(matrix[0]) * pitch) // 2


def build():
    base = vertical_gradient(SIZE, TOP, MID, BOTTOM).convert("RGBA")

    tint = Image.new("RGB", (SIZE, SIZE), (255, 70, 70))
    base = Image.composite(tint, base, glow(SIZE, (SIZE * 0.5, SIZE * 0.58), SIZE * 0.60, 110))

    hatch = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))
    hd = ImageDraw.Draw(hatch)
    for i in range(-SIZE, SIZE * 2, 24):
        hd.line([(i, 0), (i + SIZE, SIZE)], fill=(255, 255, 255, 8), width=2)
    base.alpha_composite(hatch)

    # One panel, one pitch: the letters and the heart sit on the same lattice,
    # each centred on the canvas line by its own width, with every dot landing
    # on a whole pixel.
    pitch = 34
    letters, heart = pane("SC"), HEART
    letters_h = len(letters) * pitch
    heart_h = len(heart) * pitch
    gap = 2 * pitch
    top = (SIZE - (letters_h + gap + heart_h)) // 2
    board(base, "SC", pane_ox(letters, pitch), top, pitch)
    light(base, heart, pitch, pane_ox(heart, pitch), top + letters_h + gap,
          blur=0.24, on=110)

    edge = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))
    ImageDraw.Draw(edge).rounded_rectangle([2, 2, SIZE - 3, SIZE - 3], radius=186,
                                           outline=(0, 0, 0, 100), width=4)
    base.alpha_composite(edge)

    mask = Image.new("L", (SIZE, SIZE), 0)
    ImageDraw.Draw(mask).rounded_rectangle([0, 0, SIZE - 1, SIZE - 1], radius=186, fill=255)
    base.putalpha(mask)
    return base


def main():
    logo = build()
    logo.save(os.path.join(HERE, "logo-1024.png"))
    for px, name in ((180, "icon-180.png"), (120, "icon-120.png"), (114, "icon-114.png"), (60, "icon-60.png")):
        logo.resize((px, px), Image.LANCZOS).save(os.path.join(HERE, name))
    print("wrote logo-1024.png, icon-180.png, icon-120.png, icon-114.png, icon-60.png")


if __name__ == "__main__":
    main()
