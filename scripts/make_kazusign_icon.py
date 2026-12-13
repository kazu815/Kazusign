#!/usr/bin/env python3
"""Generate the KazuSign app icon.

Black/yellow diagonal split with a geometric K whose color inverts
across the diagonal (white on black, black on yellow). The K is built
as a single mask so the junction stays clean.
"""
from PIL import Image, ImageDraw, ImageChops
import pathlib

SIZE = 1024
BLACK = (12, 12, 14)
YELLOW = (255, 212, 0)
WHITE = (245, 245, 240)


def k_mask():
    # K scaled 1.18x around the center for stronger presence at small sizes.
    def t(x, y):
        return (512 + (x - 512) * 1.18, 512 + (y - 512) * 1.18)
    mask = Image.new("L", (SIZE, SIZE), 0)
    d = ImageDraw.Draw(mask)
    d.rectangle([*t(350, 272), *t(452, 752)], fill=255)                       # stem
    d.polygon([t(452, 512), t(630, 272), t(742, 272), t(564, 512)], fill=255)  # upper arm
    d.polygon([t(540, 512), t(752, 752), t(640, 752), t(452, 580)], fill=255)  # leg
    d.polygon([t(452, 424), t(566, 512), t(452, 600)], fill=255)              # junction
    return mask


def build():
    diag = Image.new("L", (SIZE, SIZE), 0)
    ImageDraw.Draw(diag).polygon([(0, SIZE), (SIZE, 0), (SIZE, SIZE)], fill=255)
    km = k_mask()
    img = Image.new("RGB", (SIZE, SIZE), BLACK)
    img.paste(Image.new("RGB", (SIZE, SIZE), YELLOW), (0, 0), diag)
    img.paste(Image.new("RGB", (SIZE, SIZE), WHITE), (0, 0), ImageChops.subtract(km, diag))
    img.paste(Image.new("RGB", (SIZE, SIZE), BLACK), (0, 0), ImageChops.multiply(km, diag))
    return img


if __name__ == "__main__":
    img = build()
    out_dir = pathlib.Path(__file__).resolve().parent.parent / "AltStore/Resources/Icons.xcassets/AppIcon.appiconset"
    for name in ["20", "29", "40", "50", "57", "58", "60", "72", "76", "80", "87",
                 "100", "114", "120", "144", "152", "167", "180", "1024"]:
        px = int(name)
        img.resize((px, px), Image.LANCZOS).save(out_dir / f"{name}.png")
    print("KazuSign icon written to", out_dir)
