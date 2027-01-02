#!/usr/bin/env python3
"""Generate the EasyLink app icon set from the chosen source artwork.

Design (user-selected 2027-01-02): wide warm-gradient infinity ribbon
(pink -> coral -> orange -> gold, Microsoft Fluent / Copilot style)
on a white rounded square. Source artwork lives at
tools/easylink-logo-source.png; this script extracts the ribbon via a
saturation mask and recomposes every icon slot so the set is
reproducible: repo logo*.png, Android launcher mipmaps +
adaptive-icon foregrounds, TV banner, status/tile icons, in-app
assets, Windows .ico. Run from the repo root:
python3 tools/generate-icons.py
"""
import os

from PIL import Image, ImageDraw, ImageFilter, ImageFont

ROOT = os.path.join(os.path.dirname(__file__), "..")
SOURCE = os.path.join(os.path.dirname(__file__), "easylink-logo-source.png")
WHITE = (255, 255, 255, 255)
INK = (30, 27, 38, 255)


def ribbon():
    """Extract the saturated ribbon from the source as RGBA, cropped."""
    src = Image.open(SOURCE).convert("RGB")
    w, h = src.size
    px = src.load()
    alpha = Image.new("L", (w, h), 0)
    ap = alpha.load()
    for y in range(h):
        for x in range(w):
            r, g, b = px[x, y]
            sat = max(r, g, b) - min(r, g, b)
            # Soft ramp: near-white background/shadow -> transparent,
            # saturated ribbon -> opaque.
            ap[x, y] = max(0, min(255, int((sat - 28) * 255 / 90)))
    alpha = alpha.filter(ImageFilter.GaussianBlur(1.2))
    out = src.convert("RGBA")
    out.putalpha(alpha)
    bbox = alpha.point(lambda a: 255 if a > 24 else 0).getbbox()
    pad = 12
    bbox = (
        max(0, bbox[0] - pad),
        max(0, bbox[1] - pad),
        min(w, bbox[2] + pad),
        min(h, bbox[3] + pad),
    )
    return out.crop(bbox)


RIBBON = ribbon()


def _place(canvas, width_ratio):
    """Composite the ribbon centered, scaled to width_ratio of canvas."""
    size = canvas.width
    tw = int(size * width_ratio)
    th = int(RIBBON.height * tw / RIBBON.width)
    rib = RIBBON.resize((tw, th), Image.LANCZOS)
    canvas.alpha_composite(rib, ((size - tw) // 2, (size - th) // 2))
    return canvas


def icon(size, rounded=True):
    """Full icon: white (rounded) square + ribbon."""
    img = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    if rounded:
        mask = Image.new("L", (size * 4, size * 4), 0)
        ImageDraw.Draw(mask).rounded_rectangle(
            [0, 0, size * 4 - 1, size * 4 - 1],
            radius=int(size * 4 * 0.22),
            fill=255,
        )
        mask = mask.resize((size, size), Image.LANCZOS)
        img.paste(Image.new("RGBA", (size, size), WHITE), (0, 0), mask)
    else:
        img.paste(Image.new("RGBA", (size, size), WHITE), (0, 0))
    return _place(img, 0.63)  # user: logo too big, ~63% of canvas


def foreground(size):
    """Adaptive-icon foreground: ribbon in safe zone, transparent.

    Pair with @color/ic_launcher_background = white.
    """
    img = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    return _place(img, 0.44)  # adaptive: 44% of 108dp canvas = ~66% of visible 72dp


def mono_glyph(size, color=WHITE):
    """Monochrome silhouette of the ribbon (status bar / tile)."""
    img = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    tw = int(size * 0.70)
    th = int(RIBBON.height * tw / RIBBON.width)
    sil = Image.new("RGBA", RIBBON.size, color)
    sil.putalpha(RIBBON.getchannel("A"))
    sil = sil.resize((tw, th), Image.LANCZOS)
    img.alpha_composite(sil, ((size - tw) // 2, (size - th) // 2))
    return img


def tv_banner(width=320, height=180):
    """Android TV banner: icon + EasyLink wordmark on white."""
    ss = 4
    img = Image.new("RGBA", (width * ss, height * ss), WHITE)
    ic = icon(int(height * ss * 0.72))
    img.alpha_composite(ic, (int(width * ss * 0.05), (height * ss - ic.height) // 2))
    font_path = "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf"
    font = ImageFont.truetype(font_path, int(height * ss * 0.20))
    d = ImageDraw.Draw(img)
    d.text(
        (int(width * ss * 0.05) + ic.width + int(width * ss * 0.04), height * ss // 2),
        "EasyLink",
        font=font,
        fill=INK,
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

    for density, size in (
        ("mdpi", 48),
        ("hdpi", 72),
        ("xhdpi", 96),
        ("xxhdpi", 144),
        ("xxxhdpi", 192),
    ):
        save(icon(size), "android/app/src/main/res", f"mipmap-{density}", "ic_launcher.png")
        save(
            foreground(int(size * 108 / 48)),
            "android/app/src/main/res",
            f"drawable-{density}",
            "ic_launcher_foreground.png",
        )

    save(tv_banner(), "android/app/src/main/res/drawable/ic_tv_banner.png")
    save(
        Image.new("RGBA", (320, 180), WHITE),
        "android/app/src/main/res/drawable/ic_tv_banner_background.png",
    )

    save(mono_glyph(72), "android/app/src/main/res/drawable/ic_statusbar.png")
    save(mono_glyph(96), "android/app/src/main/res/drawable/ic_tile_backup.png")

    save(icon(128), "assets/images/app_icon_128.png")
    save(icon(256), "assets/images/app_icon_256.png")
    save(icon(64), "assets/images/tray.png")
    save(icon(64).convert("LA").convert("RGBA"), "assets/images/grey_tray.png")

    ico_sizes = [(16, 16), (24, 24), (32, 32), (48, 48), (64, 64), (128, 128), (256, 256)]
    ico_path = os.path.join(ROOT, "windows/runner/resources/app_icon.ico")
    icon(256).save(ico_path, format="ICO", sizes=ico_sizes)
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
