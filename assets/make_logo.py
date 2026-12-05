#!/usr/bin/env python3
"""Draw the ESPN Revival tweak logo.

The ScoreCenter 3.2 app icon (Payload/ScoreCenter.app/Icon@2x.png) is a
maroon-to-red square: the white ESPN wordmark across the top, and below it a
score panel made of LED dots. This draws the tweak's mark in the same language
-- wordmark on top, a real dot board under it, the same oxblood field and the
same faint diagonal hatch the app's background uses -- with "3.2", the build
being revived, lit up on the board.

Run from this directory:

    python3 make_logo.py

Writes logo-1024.png plus the sizes an icon needs. Pillow and system fonts only:
the board is a genuine dot grid sampled from a coverage mask, not a texture.
"""

import os

from PIL import Image, ImageDraw, ImageFilter, ImageFont

HERE = os.path.dirname(os.path.abspath(__file__))
SIZE = 1024

IMPACT = "/System/Library/Fonts/Supplemental/Impact.ttf"
# The board needs open counters to survive being cut into 14 rows of dots;
# SF's regular weight reads there where a heavy display face turns to mush.
DOT_FONT = "/System/Library/Fonts/SFNS.ttf"
HELVETICA_NEUE = "/System/Library/Fonts/HelveticaNeue.ttc"
HELVETICA_BOLD = "/System/Library/Fonts/Helvetica.ttc"

TOP = (52, 7, 9)        # oxblood, top edge
MID = (156, 15, 18)     # the red the icon glows to
BOTTOM = (88, 7, 9)
DOT_ON = (255, 231, 232)
DOT_OFF = (92, 17, 19)
SKEW = -0.16            # the italic lean the brand type has

# What the LED board spells: the ScoreCenter initials, lit like a score bug.
BOARD = "SC"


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


def skew_mask(mask, amount=SKEW):
    return mask.transform((SIZE, SIZE), Image.AFFINE,
                          (1, amount, -amount * SIZE * 0.42, 0, 1, 0),
                          resample=Image.BICUBIC)


def wordmark(base, text, top, box_height, color=(255, 255, 255)):
    """Solid italic wordmark, the way the app icon sets ESPN across its top."""
    d = ImageDraw.Draw(base)
    f = font(IMPACT, int(box_height))
    tw, th = d.textbbox((0, 0), text, font=f)[2:]
    x = (SIZE - tw) / 2
    wm = Image.new("L", (SIZE, SIZE), 0)
    ImageDraw.Draw(wm).text((x, top), text, font=f, fill=255)
    wm = skew_mask(wm)
    white = Image.new("RGBA", (SIZE, SIZE), color + (255,))
    base.paste(white, (0, 0), wm)
    return wm


def glyph_cells(ch, rows, cell):
    """One character as a small coverage grid, cells square, ready to light."""
    if ch == ".":
        # A real LED board puts a single dot on the baseline, not a fat square
        # the way Impact draws a period at this size.
        g = Image.new("L", (1, rows), 0)
        for row in range(rows - 2, rows):
            g.putpixel((0, row), 255)
        return g

    big = Image.new("L", (SIZE, SIZE), 0)
    bd = ImageDraw.Draw(big)
    f = font(DOT_FONT, int(rows * cell * 1.7))
    bd.text((SIZE / 4, SIZE / 4), ch, font=f, fill=255)
    big = skew_mask(big)
    box = big.getbbox()
    if not box:
        return None
    ch_img = big.crop(box)
    cols = max(1, int(round(ch_img.width / ch_img.height * rows)))
    return ch_img.resize((cols, rows), Image.LANCZOS)


def dot_board(base, text, box, rows, tracking=0.5):
    """Light up a dot grid wherever the glyphs cover it -- an LED scoreboard."""
    x0, y0, x1, y1 = box
    cell = (y1 - y0) / rows

    # Each character gets its own aligned cell grid, joined with a gap of about
    # half a cell, so digits never run together the way a single mask would.
    glyphs = [g for g in (glyph_cells(ch, rows, cell) for ch in text) if g]
    gap = max(3, int(round(tracking * 5)))
    cols = sum(g.width for g in glyphs) + gap * (len(glyphs) - 1)
    cov = {}
    x = 0
    for g in glyphs:
        for row in range(rows):
            for col in range(g.width):
                cov[(x + col, row)] = g.getpixel((col, row))
        x += g.width + gap

    grid_w, grid_h = cols * cell, rows * cell
    ox = x0 + ((x1 - x0) - grid_w) / 2
    oy = y0 + ((y1 - y0) - grid_h) / 2
    r = cell * 0.40

    lit = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))
    lit_d = ImageDraw.Draw(lit)
    off = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))
    off_d = ImageDraw.Draw(off)
    halo = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))
    halo_d = ImageDraw.Draw(halo)

    for row in range(rows):
        for col in range(cols):
            cx = ox + col * cell + cell / 2
            cy = oy + row * cell + cell / 2
            if cov.get((col, row), 0) > 90:
                halo_d.ellipse([cx - r * 1.35, cy - r * 1.35, cx + r * 1.35, cy + r * 1.35],
                               fill=DOT_ON + (42,))
                lit_d.ellipse([cx - r, cy - r, cx + r, cy + r], fill=DOT_ON + (255,))
            else:
                off_d.ellipse([cx - r, cy - r, cx + r, cy + r], fill=DOT_OFF + (135,))

    base.alpha_composite(off)
    base.alpha_composite(halo.filter(ImageFilter.GaussianBlur(cell * 0.22)))
    base.alpha_composite(lit)


def caption(base, text, top, size, tracking=0.34):
    d = ImageDraw.Draw(base)
    f = font(HELVETICA_NEUE, size, index=1)  # Helvetica Neue Bold
    gap = size * tracking
    widths = [d.textbbox((0, 0), ch, font=f)[2] for ch in text if ch != " "]
    total = sum(widths) + gap * (len(widths) - 1)
    x = (SIZE - total) / 2
    for ch, w in zip([c for c in text if c != " "], widths):
        d.text((x, top), ch, font=f, fill=(255, 255, 255, 240))
        x += w + gap


def build():
    base = vertical_gradient(SIZE, TOP, MID, BOTTOM).convert("RGBA")

    tint = Image.new("RGB", (SIZE, SIZE), (255, 70, 70))
    base = Image.composite(tint, base, glow(SIZE, (SIZE * 0.5, SIZE * 0.58), SIZE * 0.60, 110))

    hatch = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))
    hd = ImageDraw.Draw(hatch)
    for i in range(-SIZE, SIZE * 2, 24):
        hd.line([(i, 0), (i + SIZE, SIZE)], fill=(255, 255, 255, 8), width=2)
    base.alpha_composite(hatch)

    wordmark(base, "ESPN", top=104, box_height=186)
    dot_board(base, BOARD, (96, 384, SIZE - 96, 756), rows=12)
    caption(base, "REVIVAL", 792, 72)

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
