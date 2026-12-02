# Generates the 1024x1024 app icon. Run: python3 scripts/make_icon.py
import math, sys
from PIL import Image, ImageDraw, ImageFilter
S = 2048
img = Image.new("RGB", (S, S), (9, 10, 14))
# background glow
glow = Image.new("RGB", (S, S), (0, 0, 0))
g = ImageDraw.Draw(glow)
g.ellipse((S*0.15, S*0.2, S*0.85, S*0.9), fill=(120, 30, 20))
glow = glow.filter(ImageFilter.GaussianBlur(S*0.12))
img = Image.blend(img, glow, 0.55)
d = ImageDraw.Draw(img)
cx, cy, R = S/2, S*0.54, S*0.36
start, end = 135, 405  # 270 degree sweep (PIL angles: 0 = 3 o'clock, clockwise)
w = int(S*0.055)
box = (cx-R, cy-R, cx+R, cy+R)
d.arc(box, start, end, fill=(48, 52, 62), width=w)
# gradient arc up to redline
red_start = 345
steps = 220
for i in range(steps):
    a0 = start + (red_start-start)*i/steps
    a1 = start + (red_start-start)*(i+1)/steps + 0.6
    t = i/steps
    col = (int(255), int(150 - 80*t), int(40 - 10*t))
    d.arc(box, a0, a1, fill=col, width=w)
d.arc(box, red_start, end, fill=(255, 52, 44), width=w)
# ticks
for k in range(11):
    a = math.radians(start + 270*k/10)
    r1, r2 = R - w*0.9, R - w*0.9 - (S*0.05 if k % 2 == 0 else S*0.028)
    col = (255, 70, 60) if start + 270*k/10 >= red_start else (225, 228, 235)
    d.line((cx + r1*math.cos(a), cy + r1*math.sin(a), cx + r2*math.cos(a), cy + r2*math.sin(a)), fill=col, width=int(S*0.014))
# needle pointing into the redline
na = math.radians(360)
L = R*0.86
tip = (cx + L*math.cos(na), cy + L*math.sin(na))
perp = na + math.pi/2
bw = S*0.028
base1 = (cx + bw*math.cos(perp), cy + bw*math.sin(perp))
base2 = (cx - bw*math.cos(perp), cy - bw*math.sin(perp))
tail = (cx - S*0.06*math.cos(na), cy - S*0.06*math.sin(na))
d.polygon([tip, base1, tail, base2], fill=(255, 255, 255))
d.ellipse((cx-S*0.055, cy-S*0.055, cx+S*0.055, cy+S*0.055), fill=(255, 70, 50))
d.ellipse((cx-S*0.022, cy-S*0.022, cx+S*0.022, cy+S*0.022), fill=(20, 20, 26))
# check-engine style pulse line at bottom
pts = []
y0 = cy + R*0.62
xs = [cx - R*0.46, cx - R*0.2, cx - R*0.1, cx, cx + R*0.1, cx + R*0.2, cx + R*0.46]
ys = [y0, y0, y0 - R*0.22, y0 + R*0.16, y0 - R*0.08, y0, y0]
d.line(list(zip(xs, ys)), fill=(255, 150, 40), width=int(S*0.018), joint="curve")
img = img.resize((1024, 1024), Image.LANCZOS)
img.save(sys.argv[1] if len(sys.argv) > 1 else "Redline/Assets.xcassets/AppIcon.appiconset/icon.png")
print("ok", img.size)
