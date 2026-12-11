"""Картинки мастера установки NSIS: welcome.bmp (164x314) и header.bmp (150x57)."""
import sys
from pathlib import Path
from PIL import Image, ImageDraw, ImageFont

root = Path(sys.argv[1] if len(sys.argv) > 1 else ".")
icon = Image.open(root / "WiFyHot.png").convert("RGBA")

def gradient(w, h, top=(0, 150, 255), bot=(0, 60, 170)):
    im = Image.new("RGB", (w, h))
    d = ImageDraw.Draw(im)
    for y in range(h):
        t = y / max(1, h - 1)
        d.line([(0, y), (w, y)], fill=tuple(int(a + (b - a) * t) for a, b in zip(top, bot)))
    return im

def font(size):
    for name in ("DejaVuSans-Bold.ttf", "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf"):
        try:
            return ImageFont.truetype(name, size)
        except OSError:
            pass
    return ImageFont.load_default()

# Левая панель страниц «Добро пожаловать» / «Готово»
w = gradient(164, 314)
ic = icon.resize((112, 112), Image.LANCZOS)
w.paste(ic, (26, 70), ic)
d = ImageDraw.Draw(w)
f = font(22)
tw = d.textlength("WiFyHot", font=f)
d.text(((164 - tw) / 2, 200), "WiFyHot", font=f, fill="white")
w.save(root / "installer" / "welcome.bmp")

# Шапка остальных страниц (белый фон, иконка справа)
h = Image.new("RGB", (150, 57), "white")
ic = icon.resize((48, 48), Image.LANCZOS)
h.paste(ic, (98, 4), ic)
h.save(root / "installer" / "header.bmp")
print("ok")
