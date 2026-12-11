"""Рисует иконку WiFyHot (WiFyHot.ico + WiFyHot.png) — значок Wi-Fi на синем фоне."""
import sys
from pathlib import Path
from PIL import Image, ImageDraw

def draw(size: int) -> Image.Image:
    s = 1024  # рисуем крупно, затем уменьшаем — сглаживание
    img = Image.new("RGBA", (s, s), (0, 0, 0, 0))
    # фон: скруглённый квадрат с вертикальным градиентом
    grad = Image.new("RGBA", (s, s))
    top, bot = (0, 150, 255), (0, 70, 190)
    gd = ImageDraw.Draw(grad)
    for y in range(s):
        t = y / (s - 1)
        gd.line([(0, y), (s, y)], fill=tuple(int(a + (b - a) * t) for a, b in zip(top, bot)) + (255,))
    mask = Image.new("L", (s, s), 0)
    ImageDraw.Draw(mask).rounded_rectangle([24, 24, s - 24, s - 24], radius=220, fill=255)
    img.paste(grad, (0, 0), mask)

    d = ImageDraw.Draw(img)
    cx, cy = s // 2, 760          # центр «источника» сигнала
    white = (255, 255, 255, 255)
    width = 74
    for r in (190, 330, 470):     # три дуги Wi-Fi
        d.arc([cx - r, cy - r, cx + r, cy + r], start=225, end=315, fill=white, width=width)
    d.ellipse([cx - 62, cy - 62, cx + 62, cy + 62], fill=white)
    # оранжевая точка «раздача» в правом верхнем углу
    d.ellipse([720, 110, 900, 290], fill=(255, 145, 0, 255), outline=white, width=26)
    return img.resize((size, size), Image.LANCZOS)

out = Path(sys.argv[1] if len(sys.argv) > 1 else ".")
big = draw(256)
big.save(out / "WiFyHot.png")
big.save(out / "WiFyHot.ico", sizes=[(16, 16), (24, 24), (32, 32), (48, 48), (64, 64), (128, 128), (256, 256)])
print("ok")
