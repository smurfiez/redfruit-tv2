#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Generate the Redfruit TV launcher icon set (Android + iOS) from scratch.

Run from the repo root:  python3 scripts/gen_icons.py

Produces:
  app/android/app/src/main/res/mipmap-*/ic_launcher.png
  app/android/app/src/main/res/mipmap-*/ic_launcher_foreground.png
  app/android/app/src/main/res/drawable-*/tv_banner.png
  app/ios/Runner/Assets.xcassets/AppIcon.appiconset/*.png
"""

import os
from PIL import Image, ImageDraw, ImageFont

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
RES = os.path.join(ROOT, "app/android/app/src/main/res")
IOS = os.path.join(ROOT, "app/ios/Runner/Assets.xcassets/AppIcon.appiconset")

BG = (11, 14, 19, 255)        # #0B0E13
RED = (229, 52, 47, 255)      # fruit body
RED_DARK = (176, 30, 28, 255)
LEAF = (76, 175, 80, 255)
STEM = (120, 72, 40, 255)
WHITE = (255, 255, 255, 255)

SS = 4  # supersample factor


def _font(size, rounded=True):
    base = "/System/Library/Fonts/Supplemental"
    name = "Arial Rounded Bold.ttf" if rounded else "Arial Bold.ttf"
    try:
        return ImageFont.truetype(os.path.join(base, name), size)
    except Exception:
        return ImageFont.load_default()


def draw_fruit(d, cx, cy, r):
    """Draw a red apple-with-play mark centred at (cx, cy), radius r."""
    # body: two lobes for the classic apple silhouette
    d.ellipse([cx - r, cy - r * 0.92, cx + r, cy + r * 1.02], fill=RED)
    d.ellipse([cx - r * 0.62, cy - r * 0.30, cx + r * 0.10, cy + r * 1.02],
              fill=RED)
    # subtle bottom shading
    d.ellipse([cx - r * 0.55, cy + r * 0.35, cx + r * 0.75, cy + r * 1.02],
              fill=RED_DARK)
    # stem
    sw = max(1, int(r * 0.12))
    d.line([cx, cy - r * 0.86, cx + r * 0.06, cy - r * 1.28],
           fill=STEM, width=sw)
    # leaf
    d.ellipse([cx + r * 0.02, cy - r * 1.34, cx + r * 0.62, cy - r * 0.98],
              fill=LEAF)
    # play triangle
    t = r * 0.42
    ty = cy + r * 0.02
    d.polygon([(cx - t * 0.7, ty - t), (cx - t * 0.7, ty + t),
               (cx + t, ty)], fill=WHITE)


def make_icon(size, foreground=False):
    s = size * SS
    img = Image.new("RGBA", (s, s), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    if not foreground:
        d.rounded_rectangle([0, 0, s, s], radius=int(s * 0.22), fill=BG)
        r = s * 0.30
        draw_fruit(d, s * 0.5, s * 0.54, r)
    else:
        # adaptive foreground: keep art inside the central safe zone
        r = s * 0.23
        draw_fruit(d, s * 0.5, s * 0.52, r)
    return img.resize((size, size), Image.LANCZOS)


def make_banner(w, h):
    s = SS
    W, H = w * s, h * s
    img = Image.new("RGBA", (W, H), BG)
    d = ImageDraw.Draw(img)
    # faint accent glow behind the mark
    glow = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    gd = ImageDraw.Draw(glow)
    gd.ellipse([W * 0.02, H * 0.1, W * 0.42, H * 0.9],
               fill=(229, 52, 47, 60))
    from PIL import ImageFilter
    glow = glow.filter(ImageFilter.GaussianBlur(W * 0.03))
    img = Image.alpha_composite(img, glow)
    d = ImageDraw.Draw(img)
    r = H * 0.30
    draw_fruit(d, W * 0.20, H * 0.52, r)
    f = _font(int(H * 0.26))
    d.text((W * 0.34, H * 0.5), "Redfruit TV", font=f, fill=WHITE,
           anchor="lm")
    return img.resize((w, h), Image.LANCZOS)


def save(img, path):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    img.save(path)
    print("wrote", os.path.relpath(path, ROOT))


def main():
    legacy = {"mdpi": 48, "hdpi": 72, "xhdpi": 96, "xxhdpi": 144,
              "xxxhdpi": 192}
    foreground = {"mdpi": 108, "hdpi": 162, "xhdpi": 216, "xxhdpi": 324,
                  "xxxhdpi": 432}
    for dens, px in legacy.items():
        save(make_icon(px), os.path.join(RES, f"mipmap-{dens}",
                                         "ic_launcher.png"))
    for dens, px in foreground.items():
        save(make_icon(px, foreground=True),
             os.path.join(RES, f"mipmap-{dens}", "ic_launcher_foreground.png"))

    banners = {"xhdpi": (320, 180), "xxhdpi": (480, 270),
               "xxxhdpi": (640, 360)}
    for dens, (w, h) in banners.items():
        save(make_banner(w, h),
             os.path.join(RES, f"drawable-{dens}", "tv_banner.png"))

    # iOS app icon set (single 1024 marketing size is the source of truth;
    # Xcode down-samples for the other slots from Contents.json).
    ios_sizes = {
        "Icon-App-20x20@1x.png": 20, "Icon-App-20x20@2x.png": 40,
        "Icon-App-20x20@3x.png": 60, "Icon-App-29x29@1x.png": 29,
        "Icon-App-29x29@2x.png": 58, "Icon-App-29x29@3x.png": 87,
        "Icon-App-40x40@1x.png": 40, "Icon-App-40x40@2x.png": 80,
        "Icon-App-40x40@3x.png": 120, "Icon-App-60x60@2x.png": 120,
        "Icon-App-60x60@3x.png": 180, "Icon-App-76x76@1x.png": 76,
        "Icon-App-76x76@2x.png": 152, "Icon-App-83.5x83.5@2x.png": 167,
        "Icon-App-1024x1024@1x.png": 1024,
    }
    for name, px in ios_sizes.items():
        # iOS icons must be fully opaque, no rounded corners (the OS masks).
        s = px * SS
        img = Image.new("RGBA", (s, s), BG)
        d = ImageDraw.Draw(img)
        draw_fruit(d, s * 0.5, s * 0.54, s * 0.30)
        save(img.convert("RGB").resize((px, px), Image.LANCZOS),
             os.path.join(IOS, name))


if __name__ == "__main__":
    main()