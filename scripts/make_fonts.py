"""Converts the fontsource WOFF2 files to TTF and gives each weight its own name, so macOS can load them."""
import glob, os, sys
from fontTools.ttLib import TTFont

src, out = sys.argv[1], sys.argv[2]
os.makedirs(out, exist_ok=True)
weights = {"400": ("Regular", 400), "500": ("Medium", 500), "600": ("SemiBold", 600)}
for path in sorted(glob.glob(os.path.join(src, "*", "package", "files", "*latin-[456]00-normal.woff2"))):
    family = "InstrumentSans" if "instrument" in path else "JetBrainsMono"
    w = path.split("latin-")[1][:3]
    style, weight_class = weights[w]
    if family == "JetBrainsMono" and style != "Regular":
        continue
    font = TTFont(path)
    font.flavor = None
    pretty = "Instrument Sans" if family == "InstrumentSans" else "JetBrains Mono"
    names = font["name"]
    for rec in list(names.names):
        if rec.nameID in (1, 2, 3, 4, 6, 16, 17):
            names.removeNames(nameID=rec.nameID)
    legacy = pretty if style == "Regular" else f"{pretty} {style}"
    values = {1: legacy, 2: "Regular", 3: f"{family}-{style};shadow", 4: f"{pretty} {style}",
              6: f"{family}-{style}", 16: pretty, 17: style}
    for nid, value in values.items():
        names.setName(value, nid, 3, 1, 0x409)
        names.setName(value, nid, 1, 0, 0)
    font["OS/2"].usWeightClass = weight_class
    target = os.path.join(out, f"{family}-{style}.ttf")
    font.save(target)
    print("made", target)
