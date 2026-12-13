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
    mask = Image.new("L", (SIZE, SIZE), 0)
    d = ImageDraw.Draw(mask)
    d.rectangle([350, 272, 452, 752], fill=255)                       # stem
    d.polygon([(452, 512), (630, 272), (742, 272), (564, 512)], fill=255)  # upper arm
    d.polygon([(540, 512), (752, 752), (640, 752), (452, 580)], fill=255)  # leg
    d.polygon([(452, 424), (566, 512), (452, 600)], fill=255)         # junction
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
