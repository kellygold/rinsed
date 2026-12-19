# Draws the disk image's window background: an arrow from the app to the Applications folder.
# Over a background picture Finder draws icon names in black, in dark mode as well as light (checked on macOS 26),
# so the picture is light. The caption sits well above the bottom edge: a path bar, if the person has one on, covers
# the last 30 points.
#   uv run --no-project --with pillow python scripts/dmg/make-background.py   (writes background.tiff beside this file)
import os, subprocess, tempfile
from PIL import Image, ImageDraw, ImageFont
W, H = 660, 400
here = os.path.dirname(os.path.abspath(__file__))
def draw(scale):
    im = Image.new("RGB", (W * scale, H * scale), (214, 232, 241))
    d = ImageDraw.Draw(im)
    for y in range(H * scale):   # slightly lighter toward the bottom
        t = y / (H * scale)
        d.line([(0, y), (W * scale, y)], fill=(int(226 - 26 * t), int(240 - 18 * t), int(247 - 14 * t)))
    ice = (20, 92, 124)
    y, x0, x1, w = 178 * scale, 268 * scale, 392 * scale, 3 * scale
    d.line([(x0, y), (x1, y)], fill=ice, width=w)
    d.line([(x1 - 14 * scale, y - 12 * scale), (x1, y), (x1 - 14 * scale, y + 12 * scale)], fill=ice, width=w, joint="curve")
    font = ImageFont.truetype("/System/Library/Fonts/SFNS.ttf", 15 * scale)
    text = "Drag Rinsed to Applications"
    tw = d.textlength(text, font=font)
    d.text(((W * scale - tw) / 2, 292 * scale), text, font=font, fill=(38, 62, 76))
    return im
with tempfile.TemporaryDirectory() as tmp:
    one, two = os.path.join(tmp, "bg.png"), os.path.join(tmp, "bg@2x.png")
    draw(1).save(one, dpi=(72, 72)); draw(2).save(two, dpi=(144, 144))
    subprocess.run(["tiffutil", "-cathidpicheck", one, two, "-out", os.path.join(here, "background.tiff")], check=True)
