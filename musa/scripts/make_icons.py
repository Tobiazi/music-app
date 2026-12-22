# /// script
# dependencies = ["pillow"]
# ///
"""Draws Musa's alternate app icons into the asset catalog.

Run with `uv run scripts/make_icons.py` after changing a colour here. The
colours are also in AppIconChoice in Musa/App/AppearanceSettingsView.swift,
which draws the previews, so change both.
"""
import json
from pathlib import Path

ASSETS = Path(__file__).resolve().parent.parent / "Musa/Resources/Assets.xcassets"
SIZE = 1024
SCALE = 4

# Name: the background's top, its bottom, and the bars.
ICONS = {
    "Blue": (0x0B1A3A, 0x1D5FC4, 0xF0F5FF),
    "Teal": (0x06262C, 0x12858A, 0xEDFCFC),
    "Green": (0x0A2415, 0x1E8A45, 0xEFFCF2),
    "Orange": (0x3A1408, 0xD9701C, 0xFFF6EC),
    "Red": (0x330A10, 0xC22D3A, 0xFFF0F0),
    "Pink": (0x33102B, 0xD0478F, 0xFFF0F8),
    "Black": (0x000000, 0x1C1C1E, 0xF2F2F7),
    "Light": (0xFFFFFF, 0xE6DEFA, 0x5E209B),
}

# The bars of the main icon: left edge, top and bottom. Each is 93 wide.
BARS = [(136, 428, 597), (268, 358, 667), (400, 288, 737), (532, 386, 639), (664, 330, 695), (796, 414, 611)]
BAR_WIDTH = 93


def rgb(value: int) -> tuple[int, int, int]:
    return value >> 16 & 0xFF, value >> 8 & 0xFF, value & 0xFF


def draw(top: int, bottom: int, bars: int):
    from PIL import Image, ImageDraw

    column = Image.new("RGB", (1, SIZE))
    for y in range(SIZE):
        part = y / (SIZE - 1)
        column.putpixel((0, y), tuple(round(a + (b - a) * part) for a, b in zip(rgb(top), rgb(bottom))))
    icon = column.resize((SIZE, SIZE))
    mask = Image.new("L", (SIZE * SCALE, SIZE * SCALE))
    pen = ImageDraw.Draw(mask)
    for left, upper, lower in BARS:
        box = [left * SCALE, upper * SCALE, (left + BAR_WIDTH) * SCALE, lower * SCALE]
        pen.rounded_rectangle(box, radius=BAR_WIDTH * SCALE / 2, fill=255)
    icon.paste(rgb(bars), mask=mask.resize((SIZE, SIZE), Image.LANCZOS))
    return icon


def main() -> None:
    for name, colors in ICONS.items():
        folder = ASSETS / f"AppIcon{name}.appiconset"
        folder.mkdir(exist_ok=True)
        draw(*colors).save(folder / "icon-1024.png", optimize=True)
        contents = {
            "images": [{"filename": "icon-1024.png", "idiom": "universal", "platform": "ios", "size": "1024x1024"}],
            "info": {"author": "xcode", "version": 1},
        }
        (folder / "Contents.json").write_text(json.dumps(contents, indent=2) + "\n")


if __name__ == "__main__":
    main()
