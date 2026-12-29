import os
from PIL import Image, ImageChops, ImageDraw, ImageFilter

ROOT = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
SS = 4

SL_B, SL_T = (398, 826), (626, 198)
SL_W = 152

DARK = (11, 13, 30)
INDIGO, CYAN, PURPLE = (89, 79, 237), (23, 181, 255), (150, 70, 230)
SLASH_LOW, SLASH_HIGH = (112, 98, 255), (92, 226, 255)


def slash_mask(size=1024, w=SL_W):
    im = Image.new("L", (size * SS, size * SS), 0)
    d = ImageDraw.Draw(im)
    k = size * SS / 1024
    a, b = [(x * k, y * k) for x, y in (SL_B, SL_T)]
    r = w * k / 2
    d.line([a, b], fill=255, width=round(w * k))
    for x, y in (a, b):
        d.ellipse([x - r, y - r, x + r, y + r], fill=255)
    return im.resize((size, size), Image.LANCZOS)


def vertical(top, bottom, y0, y1, size=1024):
    ramp = Image.new("L", (1, 1024))
    ramp.putdata([round(255 * min(1, max(0, (y - y0) / (y1 - y0)))) for y in range(1024)])
    ramp = ramp.resize((size, size))
    return Image.composite(Image.new("RGB", (size, size), bottom), Image.new("RGB", (size, size), top), ramp)


def tinted(colors, alpha):
    im = colors.convert("RGBA")
    im.putalpha(alpha)
    return im


def slash_colors(size=1024):
    return vertical(SLASH_HIGH, SLASH_LOW, SL_T[1], SL_B[1], size)


def blob(color, center, radius, opacity, size=1024):
    k = size / 1024
    r = round(radius * k)
    spot = ImageChops.invert(Image.radial_gradient("L")).resize((2 * r, 2 * r), Image.BICUBIC)
    spot = spot.point(lambda v: max(0, round((v / 255 - 0.29) / 0.71 * 255)))
    spot = spot.point(lambda v: round((v / 255) ** 1.6 * 255 * opacity))
    a = Image.new("L", (size, size), 0)
    a.paste(spot, (round(center[0] * k) - r, round(center[1] * k) - r))
    return tinted(Image.new("RGB", (size, size), color), a)


def glow(size=1024):
    im = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    im.alpha_composite(blob(INDIGO, (150, 90), 820, 0.62, size))
    im.alpha_composite(blob(CYAN, (960, 860), 760, 0.42, size))
    im.alpha_composite(blob(PURPLE, (80, 1000), 600, 0.34, size))
    halo = slash_mask(size, SL_W * 1.25).filter(ImageFilter.GaussianBlur(size * 0.075)).point(lambda v: round(v * 0.75))
    im.alpha_composite(tinted(slash_colors(size), halo))
    return im


def flat(size=1024, rounded=False, bold=1.0):
    im = Image.new("RGBA", (1024, 1024), DARK + (255,))
    im.alpha_composite(glow())
    im.alpha_composite(tinted(slash_colors(), slash_mask(w=SL_W * bold)))
    if rounded:
        m = Image.new("L", (4096, 4096), 0)
        ImageDraw.Draw(m).rounded_rectangle([0, 0, 4095, 4095], radius=900, fill=255)
        im.putalpha(m.resize((1024, 1024), Image.LANCZOS))
    return im.resize((size, size), Image.LANCZOS)


def mac(size=1024):
    m = Image.new("L", (4096, 4096), 0)
    ImageDraw.Draw(m).rounded_rectangle([400, 400, 3695, 3695], radius=740, fill=255)
    m = m.resize((1024, 1024), Image.LANCZOS)
    im = Image.new("RGBA", (1024, 1024), (0, 0, 0, 0))
    im.alpha_composite(tinted(Image.new("RGB", (1024, 1024)), m.filter(ImageFilter.GaussianBlur(12)).point(lambda v: v * 3 // 10)), (0, 10))
    tile = Image.new("RGBA", (1024, 1024), (0, 0, 0, 0))
    tile.paste(flat(824), (100, 100))
    tile.putalpha(m)
    im.alpha_composite(tile)
    return im.resize((size, size), Image.LANCZOS)


def save(im, *path):
    path = os.path.join(ROOT, *path)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    im.save(path)


def main():
    layers = ("ios", "APart", "Resources", "AppIcon.icon", "Assets")
    save(glow(), *layers, "glow.png")
    save(tinted(slash_colors(), slash_mask()), *layers, "slash.png")
    save(flat().convert("RGB"), "ios", "APart", "Resources", "Assets.xcassets", "AppIcon.appiconset", "icon-1024.png")
    save(flat(512, rounded=True), "windows", "design", "icon.png")
    save(flat(44, rounded=True, bold=1.1), "windows", "menu", "Assets", "logo44.png")
    save(flat(150, rounded=True), "windows", "menu", "Assets", "logo150.png")

    save(mac(), "macos", "Resources", "AppIcon.icns")

    sizes = [16, 20, 24, 32, 40, 48, 64, 128, 256]
    frames = [flat(s, rounded=True, bold=1.2 if s <= 24 else 1.1 if s <= 48 else 1.0) for s in sizes]
    frames[-1].save(os.path.join(ROOT, "windows", "src", "apart.ico"), sizes=[(s, s) for s in sizes], append_images=frames[:-1])
    print("ok")


if __name__ == "__main__":
    main()
