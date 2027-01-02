#!/usr/bin/env python3
"""Generate the EasyLink app icon set (no upstream Karing artwork).

Design: two interlocking chain links (cyan + green) with a bolt
through the middle, on a deep-navy rounded square. Deliberately
unlike the upstream logo so the two apps cannot be confused on the
home screen. Drawn with PIL shapes at 4x and downscaled.

Outputs: repo logo*.png, Android launcher mipmaps + adaptive-icon
foregrounds, TV banner, status/tile icons, in-app assets, Windows
.ico. Run from the repo root: python3 tools/generate-icons.py
"""
import math
import os

from PIL import Image, ImageDraw, ImageFont

ROOT = os.path.join(os.path.dirname(__file__), "..")
SS = 4  # supersample factor

NAVY_TOP = (13, 27, 52, 255)
NAVY_BOTTOM = (7, 13, 28, 255)
CYAN = (34, 211, 238, 255)
GREEN = (74, 222, 128, 255)
BOLT = (250, 204, 21, 255)
WHITE = (255, 255, 255, 255)


def _link(size, color, width_ratio=0.16):
    """One chain link: thick rounded-rectangle outline, horizontal."""
    layer = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    d = ImageDraw.Draw(layer)
    w = int(size * 0.72)
    h = int(size * 0.42)
    x0, y0 = (size - w) // 2, (size - h) // 2
    d.rounded_rectangle(
        [x0, y0, x0 + w, y0 + h],
        radius=h // 2,
        outline=color,
        width=max(2, int(size * width_ratio)),
    )
    return layer


def glyph(size, mono=None):
    """Chain links + bolt on transparency, filling `size` px."""
    canvas = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    link = int(size * 0.62)
    cyan = mono or CYAN
    green = mono or GREEN
    bolt_color = mono or BOLT
    # Upper-left link tilted -45deg, lower-right link tilted -45deg,
    # offset along the diagonal so they interlock visually.
    for color, dx, dy in ((cyan, -0.16, -0.16), (green, 0.16, 0.16)):
        part = _link(link, color).rotate(45, resample=Image.BICUBIC, expand=False)
        canvas.alpha_composite(
            part,
            (
                int(size / 2 - link / 2 + dx * size),
                int(size / 2 - link / 2 + dy * size),
            ),
        )
    # Bolt through the centre.
    d = ImageDraw.Draw(canvas)
    cx, cy, s = size / 2, size / 2, size
    bolt = [
        (cx + 0.10 * s, cy - 0.30 * s),
        (cx - 0.14 * s, cy + 0.06 * s),
        (cx - 0.015 * s, cy + 0.06 * s),
        (cx - 0.10 * s, cy + 0.30 * s),
        (cx + 0.14 * s, cy - 0.06 * s),
        (cx + 0.015 * s, cy - 0.06 * s),
    ]
    # Dark outline so the bolt reads over both links.
    outline = (7, 13, 28, 255) if mono is None else (0, 0, 0, 0)
    if mono is None:
        d.polygon(
            [(x + (x - cx) * 0.22, y + (y - cy) * 0.10) for x, y in bolt],
            fill=outline,
        )
    d.polygon(bolt, fill=bolt_color)
    return canvas


def icon(size, rounded=True):
    """Full icon: navy gradient rounded square + glyph."""
    big = size * SS
    img = Image.new("RGBA", (big, big), (0, 0, 0, 0))
    # Vertical gradient.
    grad = Image.new("RGBA", (1, big))
    for y in range(big):
        t = y / max(1, big - 1)
        grad.putpixel(
            (0, y),
            tuple(
                int(NAVY_TOP[i] + (NAVY_BOTTOM[i] - NAVY_TOP[i]) * t)
                for i in range(4)
            ),
        )
    grad = grad.resize((big, big))
    if rounded:
        mask = Image.new("L", (big, big), 0)
        ImageDraw.Draw(mask).rounded_rectangle(
            [0, 0, big - 1, big - 1], radius=int(big * 0.22), fill=255
        )
        img.paste(grad, (0, 0), mask)
    else:
        img.paste(grad, (0, 0))
    g = glyph(int(big * 0.78))
    img.alpha_composite(g, ((big - g.width) // 2, (big - g.height) // 2))
    return img.resize((size, size), Image.LANCZOS)


def foreground(size):
    """Adaptive-icon foreground: glyph in the safe zone, transparent."""
    big = size * SS
    img = Image.new("RGBA", (big, big), (0, 0, 0, 0))
    g = glyph(int(big * 0.58))
    img.alpha_composite(g, ((big - g.width) // 2, (big - g.height) // 2))
    return img.resize((size, size), Image.LANCZOS)


def mono_glyph(size, color=WHITE):
    big = size * SS
    img = Image.new("RGBA", (big, big), (0, 0, 0, 0))
    g = glyph(int(big * 0.86), mono=color)
    img.alpha_composite(g, ((big - g.width) // 2, (big - g.height) // 2))
    return img.resize((size, size), Image.LANCZOS)


def tv_banner(width=320, height=180):
    """Android TV banner: icon + EasyLink wordmark on navy."""
    big_w, big_h = width * SS, height * SS
    img = Image.new("RGBA", (big_w, big_h), NAVY_BOTTOM)
    d = ImageDraw.Draw(img)
    for y in range(big_h):
        t = y / max(1, big_h - 1)
        d.line(
            [(0, y), (big_w, y)],
            fill=tuple(
                int(NAVY_TOP[i] + (NAVY_BOTTOM[i] - NAVY_TOP[i]) * t)
                for i in range(4)
            ),
        )
    ic = icon(int(big_h * 0.66))
    img.alpha_composite(ic, (int(big_w * 0.06), (big_h - ic.height) // 2))
    font_path = "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf"
    font = ImageFont.truetype(font_path, int(big_h * 0.20))
    d.text(
        (int(big_w * 0.04) + ic.width + int(big_w * 0.04), big_h // 2),
        "EasyLink",
        font=font,
        fill=WHITE,
        anchor="lm",
    )
    return img.resize((width, height), Image.LANCZOS)


def save(img, *parts):
    path = os.path.join(ROOT, *parts)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    img.save(path)
    print("wrote", os.path.relpath(path, ROOT), img.size)


def main():
    master = icon(1024)
    save(master, "logo.png")
    save(master, "logo-round.png")
    save(master, "logo-round-macos.png")
    grey = master.convert("LA").convert("RGBA")
    save(grey, "logo-round_grey.png")

    # Android legacy launcher mipmaps.
    for density, size in (
        ("mdpi", 48),
        ("hdpi", 72),
        ("xhdpi", 96),
        ("xxhdpi", 144),
        ("xxxhdpi", 192),
    ):
        save(
            icon(size),
            "android/app/src/main/res",
            f"mipmap-{density}",
            "ic_launcher.png",
        )
        # Adaptive foreground at 108dp for the same density.
        save(
            foreground(int(size * 108 / 48)),
            "android/app/src/main/res",
            f"drawable-{density}",
            "ic_launcher_foreground.png",
        )

    # TV banner (320x180) + plain navy background for its adaptive xml.
    save(tv_banner(), "android/app/src/main/res/drawable/ic_tv_banner.png")
    save(
        Image.new("RGBA", (320, 180), NAVY_BOTTOM),
        "android/app/src/main/res/drawable/ic_tv_banner_background.png",
    )

    # Status-bar / tile monochrome glyphs.
    save(mono_glyph(72), "android/app/src/main/res/drawable/ic_statusbar.png")
    save(mono_glyph(96), "android/app/src/main/res/drawable/ic_tile_backup.png")

    # In-app assets (about page, tray).
    save(icon(128), "assets/images/app_icon_128.png")
    save(icon(256), "assets/images/app_icon_256.png")
    save(icon(64), "assets/images/tray.png")
    save(icon(64).convert("LA").convert("RGBA"), "assets/images/grey_tray.png")

    # Windows .ico (multi-size) for runner + tray.
    ico_sizes = [(16, 16), (24, 24), (32, 32), (48, 48), (64, 64), (128, 128), (256, 256)]
    ico = icon(256)
    ico_path = os.path.join(ROOT, "windows/runner/resources/app_icon.ico")
    ico.save(ico_path, format="ICO", sizes=ico_sizes)
    print("wrote windows/runner/resources/app_icon.ico", ico_sizes)
    tray_ico = os.path.join(ROOT, "assets/images/tray.ico")
    icon(64).save(tray_ico, format="ICO", sizes=[(16, 16), (32, 32), (48, 48), (64, 64)])
    print("wrote assets/images/tray.ico")
    grey_ico = os.path.join(ROOT, "assets/images/grey_tray.ico")
    icon(64).convert("LA").convert("RGBA").save(
        grey_ico, format="ICO", sizes=[(16, 16), (32, 32), (48, 48), (64, 64)]
    )
    print("wrote assets/images/grey_tray.ico")


if __name__ == "__main__":
    main()
