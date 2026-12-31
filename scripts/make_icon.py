"""Draws the Shadow app icon ("s." on ink) and writes every macOS AppIcon size.

usage: python3 make_icon.py <InstrumentSans-SemiBold.ttf> <AppIcon.appiconset dir>
"""
import json
import os
import sys

from PIL import Image, ImageDraw, ImageFilter, ImageFont

font_path, out_dir = sys.argv[1], sys.argv[2]
os.makedirs(out_dir, exist_ok=True)
S = 1024
box = (100, 100, 924, 924)
r = 186

canvas = Image.new("RGBA", (S, S), (0, 0, 0, 0))
shadow = Image.new("RGBA", (S, S), (0, 0, 0, 0))
ImageDraw.Draw(shadow).rounded_rectangle((100, 112, 924, 936), radius=r, fill=(0, 0, 0, 110))
canvas.alpha_composite(shadow.filter(ImageFilter.GaussianBlur(18)))

grad = Image.new("RGBA", (S, S))
gd = ImageDraw.Draw(grad)
top, bot = (31, 41, 55), (10, 13, 18)
for y in range(S):
    t = min(max((y - 100) / 824, 0), 1)
    gd.line([(0, y), (S, y)], fill=tuple(int(top[i] + (bot[i] - top[i]) * t) for i in range(3)) + (255,))
mask = Image.new("L", (S, S), 0)
ImageDraw.Draw(mask).rounded_rectangle(box, radius=r, fill=255)
canvas.paste(grad, (0, 0), mask)
edge = Image.new("RGBA", (S, S), (0, 0, 0, 0))
ImageDraw.Draw(edge).rounded_rectangle(box, radius=r, outline=(255, 255, 255, 28), width=3)
canvas.alpha_composite(edge)

d = ImageDraw.Draw(canvas)
font = ImageFont.truetype(font_path, 560)
bb = d.textbbox((0, 0), "s", font=font)
w, h = bb[2] - bb[0], bb[3] - bb[1]
dot, gap = 96, 26
x = (S - (w + gap + dot)) / 2 - bb[0]
y = (S - h) / 2 - bb[1] + 10
d.text((x, y), "s", font=font, fill=(255, 255, 255, 255))
baseline = y + bb[3]
dx = x + bb[0] + w + gap
d.ellipse((dx, baseline - dot, dx + dot, baseline), fill=(34, 197, 94, 255))

images = []
for pt in (16, 32, 128, 256, 512):
    for scale in (1, 2):
        px = pt * scale
        name = f"icon_{pt}x{pt}{'@2x' if scale == 2 else ''}.png"
        canvas.resize((px, px), Image.LANCZOS).save(os.path.join(out_dir, name))
        images.append({"idiom": "mac", "size": f"{pt}x{pt}", "scale": f"{scale}x", "filename": name})
with open(os.path.join(out_dir, "Contents.json"), "w") as f:
    json.dump({"images": images, "info": {"author": "xcode", "version": 1}}, f, indent=2)
print("icon ok")
