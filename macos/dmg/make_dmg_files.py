import os
import sys
from datetime import timedelta

from ds_store import DSStore
from mac_alias import ALIAS_FIXED_DISK, ALIAS_KIND_FILE, Alias, TargetInfo, VolumeInfo, mac_epoch
from PIL import Image, ImageDraw, ImageFilter, ImageFont

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "..", "windows", "design"))
from make_icons import SLASH_HIGH, SLASH_LOW, flat, slash_colors, slash_mask, tinted, vertical

VOLUME = "A\u2215Part"
WINDOW, ICON = (512, 320), 128
APP, APPLICATIONS = (140, 160), (372, 160)

MARK_VOLUME_DATE, MARK_IMAGE_DATE, MARK_IMAGE_ID = 0x7A5A1D01, 0x7A5A1D02, 0x7A5A1D03

INK = (58, 48, 190)


def background(scale):
    k = scale * 4
    w, h = WINDOW
    im = Image.new("RGB", (w * k, h * k), "white")
    d = ImageDraw.Draw(im)

    side = 34 * k
    mark = tinted(slash_colors(1024), slash_mask(1024)).resize((side, side), Image.LANCZOS)
    im.paste(mark, (16 * k, 15 * k), mark)
    font = ImageFont.truetype("seguisb.ttf", 19 * k)
    d.text((45 * k, 32 * k), "A/Part", font=font, fill=INK, anchor="lm")

    m = Image.new("L", im.size, 0)
    a = ImageDraw.Draw(m)
    cx, cy, r, t = (APP[0] + APPLICATIONS[0]) / 2 * k, APP[1] * k, 15 * k, 3.6 * k
    tip = (cx + r, cy)
    for p in ((cx - r, cy), (cx + r * 0.12, cy - r * 0.88), (cx + r * 0.12, cy + r * 0.88)):
        a.line([p, tip], fill=255, width=round(t))
        for x, y in (p, tip):
            a.ellipse([x - t / 2, y - t / 2, x + t / 2, y + t / 2], fill=255)
    ramp = vertical(SLASH_LOW, SLASH_HIGH, 0, 1024, 1024).rotate(90).resize((round(2 * r + t), round(2 * r + t)))
    colors = Image.new("RGB", im.size, SLASH_LOW)
    colors.paste(ramp, (round(cx - r - t / 2), round(cy - r - t / 2)))
    im.paste(colors, (0, 0), m)
    return im.resize((w * scale, h * scale), Image.LANCZOS)


def perspective(quad, size):
    w, h = size
    rows = []
    for (x, y), (u, v) in zip(quad, ((0, 0), (w, 0), (w, h), (0, h))):
        rows.append([x, y, 1, 0, 0, 0, -u * x, -u * y, u])
        rows.append([0, 0, 0, x, y, 1, -v * x, -v * y, v])
    n = 8
    for i in range(n):
        p = max(range(i, n), key=lambda r: abs(rows[r][i]))
        rows[i], rows[p] = rows[p], rows[i]
        rows[i] = [c / rows[i][i] for c in rows[i]]
        for r in range(n):
            if r != i:
                rows[r] = [a - rows[r][i] * b for a, b in zip(rows[r], rows[i])]
    return [r[8] for r in rows]


def drive():
    s = 2048
    quad = [(300, 190), (1748, 190), (1900, 1640), (148, 1640)]
    face = flat(1024)
    top = face.convert("RGB").transform((s, s), Image.PERSPECTIVE, perspective(quad, (1024, 1024)), Image.BICUBIC)

    lid = Image.new("L", (1024, 1024), 0)
    ImageDraw.Draw(lid).rounded_rectangle([0, 0, 1023, 1300], radius=110, fill=255)
    lid = lid.transform((s, s), Image.PERSPECTIVE, perspective(quad, (1024, 1024)), Image.BICUBIC)

    base = Image.new("L", (s, s), 0)
    ImageDraw.Draw(base).rounded_rectangle([148, 1490, 1900, 1850], radius=150, fill=255)
    body = Image.new("L", (s, s), 0)
    body.paste(255, (0, 0), lid)
    body.paste(255, (0, 0), base)

    im = Image.new("RGBA", (s, s), (0, 0, 0, 0))
    shadow = body.filter(ImageFilter.GaussianBlur(26)).point(lambda v: v * 9 // 20)
    im.alpha_composite(tinted(Image.new("RGB", (s, s)), shadow), (0, 24))
    im.alpha_composite(tinted(Image.new("RGB", (s, s), (24, 24, 52)), base))
    im.alpha_composite(tinted(top, lid))

    inner = lid.filter(ImageFilter.MinFilter(9)).filter(ImageFilter.MinFilter(5))
    edge = Image.composite(Image.new("L", (s, s), 0), lid, inner).point(lambda v: v * 2 // 5)
    im.alpha_composite(tinted(Image.new("RGB", (s, s), (170, 175, 255)), edge))

    front = Image.new("L", (s, s), 0)
    ImageDraw.Draw(front).rounded_rectangle([176, 1590, 1872, 1822], radius=112, fill=255)
    im.alpha_composite(tinted(vertical((236, 238, 246), (186, 190, 208), 795, 911).resize((s, s)), front))
    d = ImageDraw.Draw(im)
    d.ellipse([1720, 1678, 1776, 1734], fill=(70, 224, 128, 255))
    return im.resize((1024, 1024), Image.LANCZOS)


def layout():
    date = lambda mark: mac_epoch + timedelta(seconds=mark)
    a = Alias()
    a.volume = VolumeInfo(VOLUME, date(MARK_VOLUME_DATE), b"H+", ALIAS_FIXED_DISK, 0, b"\0\0")
    a.volume.posix_path = "/Volumes/" + VOLUME
    a.target = TargetInfo(ALIAS_KIND_FILE, ".background.tiff", 2, MARK_IMAGE_ID, date(MARK_IMAGE_DATE), b"\0\0\0\0", b"\0\0\0\0")
    a.target.folder_name = VOLUME
    a.target.posix_path = "/.background.tiff"
    a.target.carbon_path = VOLUME + ":.background.tiff"

    path = os.path.join(HERE, "DS_Store")
    if os.path.exists(path):
        os.remove(path)
    with DSStore.open(path, "w+") as d:
        d["."]["vSrn"] = ("long", 1)
        d["."]["bwsp"] = {
            "ShowStatusBar": False, "ShowToolbar": False, "ShowTabView": False, "ShowPathbar": False, "ShowSidebar": False,
            "ContainerShowSidebar": False, "PreviewPaneVisibility": False, "SidebarWidth": 180,
            "WindowBounds": "{{200, 160}, {%d, %d}}" % WINDOW,
        }
        d["."]["icvp"] = {
            "viewOptionsVersion": 1, "backgroundType": 2, "backgroundImageAlias": a.to_bytes(),
            "backgroundColorRed": 1.0, "backgroundColorGreen": 1.0, "backgroundColorBlue": 1.0,
            "gridOffsetX": 0.0, "gridOffsetY": 0.0, "gridSpacing": 100.0, "arrangeBy": "none",
            "showIconPreview": False, "showItemInfo": False, "labelOnBottom": True, "textSize": 16.0, "iconSize": float(ICON),
            "scrollPositionX": 0.0, "scrollPositionY": 0.0,
        }
        d["."]["icvl"] = (b"type", b"icnv")
        d[VOLUME + ".app"]["Iloc"] = APP
        d["Applications"]["Iloc"] = APPLICATIONS


def main():
    normal, retina = background(1), background(2)
    retina.encoderinfo = {"dpi": (144, 144), "compression": "tiff_lzw"}
    normal.save(os.path.join(HERE, "background.tiff"), save_all=True, append_images=[retina], dpi=(72, 72), compression="tiff_lzw")
    drive().save(os.path.join(HERE, "VolumeIcon.icns"))
    layout()
    print("ok")


if __name__ == "__main__":
    main()
