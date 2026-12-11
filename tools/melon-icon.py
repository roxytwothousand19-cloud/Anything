# Generates the application icon (a small melon): anything.ico,
# anything.icns and melon.png (128 px, used in the README). Usage: python3 tools/melon-icon.py <output folder>
import sys, math
from PIL import Image, ImageDraw, ImageFilter, ImageChops

out = sys.argv[1]
S = 1024
img = Image.new("RGBA", (S, S), (0, 0, 0, 0))

# body: slightly wide ellipse, low in the frame to leave room for the stem
cx, cy, rx, ry = S * 0.5, S * 0.56, S * 0.42, S * 0.38
box = (cx - rx, cy - ry, cx + rx, cy + ry)

body = Image.new("RGBA", (S, S), (0, 0, 0, 0))
d = ImageDraw.Draw(body)
d.ellipse(box, fill=(108, 186, 72, 255))

# dark wavy stripes, curving with the shape
stripes = Image.new("RGBA", (S, S), (0, 0, 0, 0))
ds = ImageDraw.Draw(stripes)
n = 7
for i in range(n):
    t = (i + 0.5) / n * 2 - 1          # -1..1 across the melon
    pts_l, pts_r = [], []
    for k in range(121):
        v = k / 120 * 2 - 1            # -1..1 top to bottom
        y = cy + v * ry
        bulge = math.sqrt(max(0.0, 1 - v * v))
        x = cx + t * rx * bulge
        wave = math.sin(v * 9 + i) * S * 0.008
        w = S * 0.032 * (0.35 + 0.65 * bulge)
        pts_l.append((x - w + wave, y))
        pts_r.append((x + w + wave, y))
    ds.polygon(pts_l + pts_r[::-1], fill=(36, 105, 40, 255))
mask = Image.new("L", (S, S), 0)
ImageDraw.Draw(mask).ellipse(box, fill=255)
body.alpha_composite(Image.composite(stripes, Image.new("RGBA", (S, S)), mask))

# shading: darker towards lower right, highlight upper left
shade = Image.new("L", (S, S), 0)
ImageDraw.Draw(shade).ellipse((cx - rx * 0.75, cy - ry * 0.95, cx + rx * 1.35, cy + ry * 1.25), fill=0)
dark = Image.new("L", (S, S), 0)
ImageDraw.Draw(dark).ellipse(box, fill=110)
ImageDraw.Draw(dark).ellipse((cx - rx * 1.25, cy - ry * 1.3, cx + rx * 0.7, cy + ry * 0.75), fill=0)
dark = dark.filter(ImageFilter.GaussianBlur(S * 0.06))
dark = ImageChops.multiply(dark, mask)
body = Image.composite(Image.new("RGBA", (S, S), (10, 40, 10, 255)), body,
                       dark).copy()
body.putalpha(mask)

hl = Image.new("L", (S, S), 0)
ImageDraw.Draw(hl).ellipse((cx - rx * 0.62, cy - ry * 0.78, cx - rx * 0.12, cy - ry * 0.38), fill=150)
hl = hl.filter(ImageFilter.GaussianBlur(S * 0.03))
body = Image.composite(Image.new("RGBA", (S, S), (235, 255, 220, 255)), body, hl)
body.putalpha(mask)

# soft outline for contrast on light and dark panels
outline = Image.new("RGBA", (S, S), (0, 0, 0, 0))
ImageDraw.Draw(outline).ellipse(box, outline=(25, 70, 28, 255), width=int(S * 0.018))

img.alpha_composite(body)
img.alpha_composite(outline)

# stem and leaf
d = ImageDraw.Draw(img)
top = cy - ry
d.line([(cx, top + S * 0.03), (cx - S * 0.02, top - S * 0.07)], fill=(110, 75, 40, 255), width=int(S * 0.035))
leaf = [(cx - S * 0.005, top - S * 0.03)]
for k in range(41):
    a = k / 40 * math.pi
    leaf.append((cx + S * 0.02 + S * 0.17 * k / 40, top - S * 0.03 - math.sin(a) * S * 0.07))
for k in range(40, -1, -1):
    a = k / 40 * math.pi
    leaf.append((cx + S * 0.02 + S * 0.17 * k / 40, top - S * 0.03 + math.sin(a) * S * 0.025))
d.polygon(leaf, fill=(70, 160, 60, 255), outline=(30, 85, 30, 255), width=int(S * 0.01))
d.line([(cx + S * 0.03, top - S * 0.035), (cx + S * 0.17, top - S * 0.045)], fill=(40, 110, 40, 255), width=int(S * 0.008))

img.save(out + "/melon-1024.png")
sizes = [16, 24, 32, 48, 64, 128, 256]
# BMP entries: the LCL icon reader does not accept PNG-compressed ICO entries
img.save(out + "/anything.ico", sizes=[(s, s) for s in sizes], bitmap_format="bmp")
img.resize((256, 256), Image.LANCZOS).save(out + "/melon-256.png")
img.resize((128, 128), Image.LANCZOS).save(out + "/melon.png", optimize=True)
# preview sheet: sizes on light and dark background
sheet = Image.new("RGBA", (620, 300), (240, 240, 240, 255))
ImageDraw.Draw(sheet).rectangle((0, 150, 620, 300), fill=(40, 40, 45, 255))
x = 10
for s in [16, 24, 32, 48, 64, 128]:
    ic = img.resize((s, s), Image.LANCZOS)
    sheet.alpha_composite(ic, (x, 75 - s // 2))
    sheet.alpha_composite(ic, (x, 225 - s // 2))
    x += s + 20
sheet.save(out + "/preview.png")
try:
    img.save(out + "/anything.icns")
    print("icns ok")
except Exception as e:
    print("icns failed:", e)
