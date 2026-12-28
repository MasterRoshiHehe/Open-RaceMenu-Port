"""Draws the category icons of the menu (white on clear, 64 px), the mouse pointer and the phone app's icon (128 px). Our own shapes, nothing taken from Skyrim or SkyUI."""
import math
import sys
from pathlib import Path

from PIL import Image, ImageDraw

S = 1024  # drawn large, saved small
OUT = 64


def curve(points, closed=True, n=24):
    """A smooth line through the points (Catmull-Rom)."""
    p = points
    out = []
    count = len(p) if closed else len(p) - 1
    for i in range(count):
        a, b, c, d = (p[(i + k) % len(p)] if closed else p[max(0, min(len(p) - 1, i + k))] for k in (-1, 0, 1, 2))
        for s in range(n):
            t = s / n
            out.append(tuple(
                0.5 * (2 * b[k] + (c[k] - a[k]) * t + (2 * a[k] - 5 * b[k] + 4 * c[k] - d[k]) * t * t
                       + (3 * b[k] - a[k] - 3 * c[k] + d[k]) * t ** 3)
                for k in (0, 1)))
    if not closed:
        out.append(p[-1])
    return out


class Pen:
    def __init__(self):
        self.img = Image.new("L", (S, S), 0)
        self.d = ImageDraw.Draw(self.img)

    def at(self, pts):
        return [(x * S / 100, y * S / 100) for x, y in pts]

    def fill(self, pts, v=255):
        self.d.polygon(self.at(pts), fill=v)

    def line(self, pts, w=6, v=255, closed=False):
        pts = list(pts) + ([pts[0]] if closed else [])
        px = self.at(pts)
        self.d.line(px, fill=v, width=int(w * S / 100), joint="curve")
        r = w * S / 200
        for x, y in px:
            self.d.ellipse((x - r, y - r, x + r, y + r), fill=v)

    def disc(self, x, y, rx, ry=None, v=255):
        ry = ry or rx
        (a, b), (c, d) = self.at([(x - rx, y - ry), (x + rx, y + ry)])
        self.d.ellipse((a, b, c, d), fill=v)

    def box(self, x0, y0, x1, y1, r=0, v=255):
        (a, b), (c, d) = self.at([(x0, y0), (x1, y1)])
        self.d.rounded_rectangle((a, b, c, d), radius=r * S / 100, fill=v)


def mirror(half):
    return half + [(100 - x, y) for x, y in reversed(half)]


def presets(p):
    p.fill([(28, 12), (72, 12), (72, 88), (50, 68), (28, 88)])
    p.box(38, 26, 62, 32, 3, 0)
    p.box(38, 40, 62, 46, 3, 0)


def character(p):
    p.disc(66, 32, 13, 15)
    p.fill(curve([(44, 86), (48, 62), (66, 54), (84, 62), (90, 86)]) )
    p.disc(38, 40, 19, 21, 0)
    p.fill(curve([(4, 96), (12, 66), (38, 58), (64, 66), (72, 96)]), 0)
    p.disc(38, 40, 14, 16)
    p.fill(curve([(12, 88), (18, 70), (38, 62), (58, 70), (64, 88)]))


def body(p):
    p.disc(50, 14, 8, 9)
    p.fill(curve(mirror([(47, 25), (33, 29), (31, 40), (37, 51), (31, 68), (36, 92), (47, 92), (49, 74)]), n=16))
    p.line([(32, 32), (24, 50), (28, 66)], 6)
    p.line([(68, 32), (76, 50), (72, 66)], 6)


def skin(p):
    p.fill(curve([(50, 10), (62, 32), (76, 56), (70, 80), (50, 90), (30, 80), (24, 56), (38, 32)]))
    p.line(curve([(36, 60), (40, 74), (52, 79)], closed=False), 5, 0)


def head(p):
    p.fill(curve([(48, 10), (70, 18), (76, 36), (84, 50), (77, 55), (77, 68), (72, 76), (60, 76), (58, 92), (30, 92),
                  (32, 72), (20, 54), (20, 30), (32, 14)], n=16))


def face(p):
    outline = curve([(50, 10), (72, 18), (80, 42), (72, 70), (50, 90), (28, 70), (20, 42), (28, 18)])
    p.line(outline, 6, closed=True)
    p.disc(38, 44, 5, 4)
    p.disc(62, 44, 5, 4)
    p.line([(50, 46), (47, 59), (53, 59)], 3.5)
    p.line(curve([(40, 71), (50, 74), (60, 71)], closed=False), 4.5)


def eyes(p):
    almond = curve([(6, 52), (26, 32), (50, 25), (74, 32), (94, 52), (74, 69), (50, 75), (26, 69)])
    p.line(almond, 6, closed=True)
    p.disc(50, 50, 17)
    p.disc(50, 50, 7, v=0)
    p.disc(57, 43, 4)


def mouth(p):
    p.fill(curve([(5, 48), (26, 34), (40, 28), (50, 33), (60, 28), (74, 34), (95, 48), (76, 64), (50, 74), (24, 64)]))
    p.line(curve([(12, 49), (34, 47), (50, 51), (66, 47), (88, 49)], closed=False), 4, 0)


def hair(p):
    p.box(12, 22, 88, 42, 6)
    for i in range(9):
        x = 14 + i * 8.6
        p.box(x, 40, x + 4.4, 80 if i not in (0, 8) else 84, 2)


def makeup(p):
    p.box(32, 56, 68, 90, 4)
    p.box(37, 40, 63, 53, 2)
    p.fill([(40, 38), (40, 22), (60, 10), (60, 38)])


def piercings(p):
    ring = [(50 + 30 * math.cos(a), 52 + 30 * math.sin(a)) for a in (math.radians(d) for d in range(-68, 249, 4))]
    p.line(ring, 7)
    p.disc(50, 20, 10)


def tattoos(p):
    heart = curve([(50, 30), (66, 14), (86, 22), (86, 44), (70, 66), (50, 86), (30, 66), (14, 44), (14, 22), (34, 14)])
    p.fill(heart)
    p.fill([(2, 40), (98, 52), (98, 70), (2, 58)], 0)
    p.fill([(4, 44), (96, 55.5), (96, 66), (4, 54.5)])


def workout(p):
    p.box(24, 45, 76, 55, 2)
    for x in (18, 70):
        p.box(x, 24, x + 12, 76, 4)
    for x in (6, 84):
        p.box(x, 34, x + 10, 66, 4)


ICONS = [presets, character, body, skin, head, face, eyes, mouth, hair, makeup, piercings, tattoos, workout]

def phone_icon():
    """The face of the menu on a rounded tile, with a slider under it."""
    pen = Pen()
    face(pen)
    glyph = pen.img.resize((78, 78), Image.LANCZOS)
    base = Image.new("RGB", (128, 128))
    d = ImageDraw.Draw(base)
    for y in range(128):  # bronze into near black
        t = y / 127
        d.line((0, y, 128, y), fill=tuple(int(a + (b - a) * t) for a, b in zip((146, 104, 48), (30, 24, 26))))
    base.paste((245, 243, 236), (25, 12), glyph)
    bar = Image.new("L", (512, 512), 0)
    b = ImageDraw.Draw(bar)
    b.rounded_rectangle((100, 408, 412, 424), 8, fill=170)
    b.ellipse((250, 388, 306, 444), fill=255)
    base.paste((237, 194, 107), (0, 0), bar.resize((128, 128), Image.LANCZOS))
    mask = Image.new("L", (512, 512), 0)
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, 511, 511), 72, fill=255)
    base.putalpha(mask.resize((128, 128), Image.LANCZOS))
    return base


def pointer():
    """An arrow with its tip in the top left corner."""
    shape = [(6, 6), (6, 82), (26, 64), (40, 94), (54, 88), (41, 59), (68, 59)]
    edge, inner = Image.new("L", (800, 800), 0), Image.new("L", (800, 800), 0)
    at = [(x * 8, y * 8) for x, y in shape]
    ImageDraw.Draw(edge).line(at + at[:2], fill=255, width=76, joint="curve")
    ImageDraw.Draw(edge).polygon(at, fill=255)
    ImageDraw.Draw(inner).polygon(at, fill=255)
    edge, inner = (i.resize((64, 64), Image.LANCZOS) for i in (edge, inner))
    img = Image.new("RGB", (64, 64), (10, 10, 12))
    img.paste((245, 243, 236), (0, 0), inner)
    img.putalpha(edge)
    return img


if __name__ == "__main__":
    out = Path(sys.argv[1])
    out.mkdir(parents=True, exist_ok=True)
    for draw in ICONS:
        pen = Pen()
        draw(pen)
        alpha = pen.img.resize((OUT, OUT), Image.LANCZOS)
        img = Image.new("RGBA", (OUT, OUT), (255, 255, 255, 0))
        img.putalpha(alpha)
        img.save(out / f"{draw.__name__}.png")
    phone_icon().save(out / "phone.png")
    pointer().save(out / "pointer.png")
