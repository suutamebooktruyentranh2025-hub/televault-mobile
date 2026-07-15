#!/usr/bin/env python3
"""Generate TeleVault Mobile launcher icons matching TeleVault Desktop."""

from pathlib import Path
import sys
from typing import Optional
from PIL import Image, ImageDraw, ImageFilter

ROOT = Path(__file__).resolve().parent.parent
ASSETS_ICON_DIR = ROOT / "assets" / "icon"
MASTER_RGBA_PATH = ASSETS_ICON_DIR / "icon.png"

ANDROID_RES = ROOT / "android" / "app" / "src" / "main" / "res"
ANDROID_LEGACY_SIZES = {
    "mipmap-mdpi": 48,
    "mipmap-hdpi": 72,
    "mipmap-xhdpi": 96,
    "mipmap-xxhdpi": 144,
    "mipmap-xxxhdpi": 192,
}

MACOS_ICONSET = ROOT / "macos" / "Runner" / "Assets.xcassets" / "AppIcon.appiconset"
MACOS_SIZES = {
    "app_icon_16.png": 16,
    "app_icon_32.png": 32,
    "app_icon_64.png": 64,
    "app_icon_128.png": 128,
    "app_icon_256.png": 256,
    "app_icon_512.png": 512,
    "app_icon_1024.png": 1024,
}

IOS_ICONSET = ROOT / "ios" / "Runner" / "Assets.xcassets" / "AppIcon.appiconset"
IOS_SIZES = {
    "Icon-App-20x20@1x.png": 20,
    "Icon-App-20x20@2x.png": 40,
    "Icon-App-20x20@3x.png": 60,
    "Icon-App-29x29@1x.png": 29,
    "Icon-App-29x29@2x.png": 58,
    "Icon-App-29x29@3x.png": 87,
    "Icon-App-40x40@1x.png": 40,
    "Icon-App-40x40@2x.png": 80,
    "Icon-App-40x40@3x.png": 120,
    "Icon-App-60x60@2x.png": 120,
    "Icon-App-60x60@3x.png": 180,
    "Icon-App-76x76@1x.png": 76,
    "Icon-App-76x76@2x.png": 152,
    "Icon-App-83.5x83.5@2x.png": 167,
    "Icon-App-1024x1024@1x.png": 1024,
}

GREEN_RGB = (52, 168, 83)
BLUE_RGB = (66, 133, 244)


def draw_motif(draw: ImageDraw.ImageDraw, center_x: float, center_y: float, scale: float, alpha: Optional[int] = None) -> None:
    tx = center_x - 24.0 * scale
    ty = center_y - 20.0 * scale
    green = (*GREEN_RGB, alpha) if alpha is not None else GREEN_RGB
    blue = (*BLUE_RGB, alpha) if alpha is not None else BLUE_RGB

    poly_green = [
        (tx + 14 * scale, ty + 20 * scale),
        (tx + 22 * scale, ty + 6 * scale),
        (tx + 34 * scale, ty + 6 * scale),
        (tx + 26 * scale, ty + 20 * scale),
    ]
    poly_blue = [
        (tx + 6 * scale, ty + 34 * scale),
        (tx + 14 * scale, ty + 20 * scale),
        (tx + 34 * scale, ty + 20 * scale),
        (tx + 42 * scale, ty + 34 * scale),
    ]
    draw.polygon(poly_green, fill=green)
    draw.polygon(poly_blue, fill=blue)


def render_rgba_squircle_master() -> Image.Image:
    scale = 2
    canvas_size = 1024 * scale
    im = Image.new("RGBA", (canvas_size, canvas_size), (0, 0, 0, 0))

    x0 = y0 = 100 * scale
    sw = sh = 824 * scale
    sr = 185 * scale

    shadow_img = Image.new("RGBA", (canvas_size, canvas_size), (0, 0, 0, 0))
    shadow_draw = ImageDraw.Draw(shadow_img)
    dy = 18 * scale
    shadow_draw.rounded_rectangle(
        [x0, y0 + dy, x0 + sw, y0 + sh + dy],
        radius=sr,
        fill=(0, 0, 0, int(255 * 0.24)),
    )
    shadow_img = shadow_img.filter(ImageFilter.GaussianBlur(radius=24 * scale))
    im.alpha_composite(shadow_img)

    base_img = Image.new("RGBA", (canvas_size, canvas_size), (0, 0, 0, 0))
    base_draw = ImageDraw.Draw(base_img)
    base_draw.rounded_rectangle(
        [x0, y0, x0 + sw, y0 + sh],
        radius=sr,
        fill=(255, 255, 255, 255),
    )
    base_draw.rounded_rectangle(
        [x0, y0, x0 + sw, y0 + sh],
        radius=sr,
        outline=(0, 0, 0, 20),
        width=max(1, int(1.5 * scale)),
    )
    draw_motif(base_draw, canvas_size / 2.0, canvas_size / 2.0, 16.5 * scale, alpha=255)
    im.alpha_composite(base_img)

    return im.resize((1024, 1024), Image.Resampling.LANCZOS)


def render_ios_rgb_master() -> Image.Image:
    scale = 2
    canvas_size = 1024 * scale
    im = Image.new("RGB", (canvas_size, canvas_size), (255, 255, 255))
    draw = ImageDraw.Draw(im)
    draw_motif(draw, canvas_size / 2.0, canvas_size / 2.0, 18.5 * scale)
    return im.resize((1024, 1024), Image.Resampling.LANCZOS)


def save_resized(master: Image.Image, path: Path, size: int) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    resized = master if master.size == (size, size) else master.resize((size, size), Image.Resampling.LANCZOS)
    resized.save(path, "PNG")


def verify_png(path: Path, expected_size: int, expected_mode: str) -> None:
    with Image.open(path) as img:
        if img.size != (expected_size, expected_size):
            raise SystemExit(f"ERROR: {path} size {img.size} != ({expected_size}, {expected_size})")
        if img.mode != expected_mode:
            raise SystemExit(f"ERROR: {path} mode {img.mode} != {expected_mode}")


def main() -> int:
    ASSETS_ICON_DIR.mkdir(parents=True, exist_ok=True)

    if MASTER_RGBA_PATH.exists():
        rgba_master = Image.open(MASTER_RGBA_PATH).convert("RGBA")
        if rgba_master.size != (1024, 1024):
            rgba_master = rgba_master.resize((1024, 1024), Image.Resampling.LANCZOS)
    else:
        rgba_master = render_rgba_squircle_master()
        rgba_master.save(MASTER_RGBA_PATH, "PNG")

    verify_png(MASTER_RGBA_PATH, 1024, "RGBA")
    if rgba_master.getpixel((0, 0))[3] != 0:
        raise SystemExit("ERROR: master RGBA icon corner must be transparent")

    for name, size in MACOS_SIZES.items():
        out = MACOS_ICONSET / name
        save_resized(rgba_master, out, size)
        verify_png(out, size, "RGBA")

    for folder, size in ANDROID_LEGACY_SIZES.items():
        out = ANDROID_RES / folder / "ic_launcher.png"
        save_resized(rgba_master, out, size)
        verify_png(out, size, "RGBA")

    ios_master = render_ios_rgb_master()
    for name, size in IOS_SIZES.items():
        out = IOS_ICONSET / name
        save_resized(ios_master, out, size)
        verify_png(out, size, "RGB")

    print(
        f"Generated {len(MACOS_SIZES)} macOS icons (RGBA), "
        f"{len(ANDROID_LEGACY_SIZES)} Android legacy icons (RGBA), "
        f"and {len(IOS_SIZES)} iOS icons (RGB)."
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
