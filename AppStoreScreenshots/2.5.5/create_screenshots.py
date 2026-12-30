#!/usr/bin/env python3
"""Render en-US storefront artwork from the unmodified XCTest attachments in raw*/."""
import hashlib
import io
import json
from pathlib import Path

import PIL
from PIL import Image, ImageCms, ImageDraw, ImageFilter, ImageFont

ROOT = Path(__file__).resolve().parent
FONT = "/System/Library/Fonts/HelveticaNeue.ttc"
DATE = "2026-12-28"
SPEC = "https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications/"
# Phone capture, tablet capture, export name, title, highlight, background and accent.
STORY = [
    ("01-home", "01-home", "01-today", "Your training,", "day by day.", "#302864", "#bcb2ff"),
    ("02-breakdown", "02-workouts", "02-volume", "See every rep", "add up.", "#42205f", "#e7afff"),
    ("04-stats", "04-stats", "03-run-stats", "Look inside", "each run.", "#09414a", "#75f3df"),
    ("05-weight", "05-weight", "04-weight", "Follow your", "weight trend.", "#0d4134", "#86f3bb"),
    ("03-training", "03-training", "05-training", "Plan your", "next workout.", "#163166", "#97cbff"),
    ("06-running-assistant", "06-running-assistant", "06-running-plan", "From week one", "to your 5K.", "#0c3d5d", "#8ce0ff"),
]
WATCH = ["store-01-home", "store-02-active", "sets-rest", "store-04-editor", "store-05-finish", "store-06-history"]
SIZES = {
    "final": (1320, 2868), "final-6.5": (1284, 2778), "final-medium": (1206, 2622),
    "final-ipad-13": (2064, 2752), "watch-46mm": (416, 496), "watch-ultra-49mm": (422, 514),
}
DEVICES = {
    "raw": "iPhone 18 Pro, iOS 27.3", "raw-ipad-13": "iPad Pro 13-inch (M5), iOS 27.3",
    "raw-watch-46mm": "Apple Watch Series 12 (46mm), watchOS 27.3",
    "raw-watch-ultra-49mm": "Apple Watch Ultra 4 (49mm), watchOS 27.3",
}
SRGB = ImageCms.ImageCmsProfile(ImageCms.createProfile("sRGB"))


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def capture(path):
    with Image.open(path) as im:
        if "icc_profile" in im.info:
            src = ImageCms.getOpenProfile(io.BytesIO(im.info["icc_profile"]))
            im = ImageCms.profileToProfile(im, src, SRGB, outputMode="RGB")
        else:
            assert "srgb" in im.info, path
        return Image.frombytes("RGB", im.size, im.convert("RGB").tobytes())


# Visible height per 330 points of width. End each phone composition between rows.
VISIBLE = {"01-home": 647, "02-breakdown": 707, "04-stats": 633,
           "05-weight": 513, "03-training": 601, "06-running-assistant": 647}


def shell(canvas, screen, tablet, name):
    w, h = canvas.size
    target = round(w * 0.775) if tablet else min(round(w*0.88), round(h*0.78*330/VISIBLE[name]))
    tall = round(screen.height * target / screen.width)
    x, y = (w - target) // 2, h - (tall+120 if tablet else round(target*VISIBLE[name]/330))
    radius, rim = (36, 54) if tablet else (round(target * 0.135), 32)
    shadow = Image.new("L", canvas.size)
    ImageDraw.Draw(shadow).rounded_rectangle((x-rim, y-rim+30, x+target+rim, y+tall+rim+30), radius+rim, 175)
    canvas.paste("#030617", mask=shadow.filter(ImageFilter.GaussianBlur(52)), box=(0, 0, w, h))
    draw = ImageDraw.Draw(canvas)
    if not tablet:
        for edge, top, length in [(x-rim, 300, 75), (x-rim, 460, 147), (x-rim, 650, 147), (x+target+rim, 560, 228)]:
            draw.rounded_rectangle((edge-7, y+top, edge+7, y+top+length), 6, "#737783", "#b4b8c2", 2)
    for inset, tint in [(0, "#15171b"), (2, "#c2c6cc"), (4, "#6a707b"), (8, "#3b3d43"),
                        (11, "#8c929c"), (13, "#060709")]:
        b = rim - inset
        draw.rounded_rectangle((x-b, y-b, x+target+b-1, y+tall+b-1), radius+b, tint)
    mask = Image.new("L", (target*2, tall*2))
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, mask.width-1, mask.height-1), radius*2, 255)
    canvas.paste(screen.resize((target, tall), Image.Resampling.LANCZOS), (x, y),
                 mask.resize((target, tall), Image.Resampling.LANCZOS))
    if not tablet:
        mid = w//2
        # The simulator supplies the entire native status bar, leaving the cutout area empty.
        draw.rounded_rectangle((mid-target//7, y+27, mid+target//7, y+104), 39, "#020203")
        draw.ellipse((mid+86, y+52, mid+112, y+78), "#10111a")
        draw.ellipse((mid+91, y+57, mid+107, y+73), "#182039")
    return y-rim


def compose(screen, item, size, tablet):
    w, h = size
    _, _, _, line1, line2, top, accent = item
    gradient = Image.linear_gradient("L").resize(size)
    canvas = Image.composite(Image.new("RGB", size, "#06091a"), Image.new("RGB", size, top), gradient)
    # Concentric arcs echo the weight plates, behind the device only.
    draw = ImageDraw.Draw(canvas, "RGBA")
    for i in range(7):
        r = w * (0.46 + i * 0.044)
        cy = h * 0.62
        draw.ellipse((w/2-r, cy-r, w/2+r, cy+r), outline=accent+"39", width=3)
    margin = round(w * 0.072)
    mark = ImageFont.truetype(FONT, 40 if tablet else 35, index=1)
    draw.text((margin, 78), "PACE & PLATES", font=mark, fill="white", anchor="lt")
    draw.text((w-margin, 78), "Sample data", font=ImageFont.truetype(FONT, mark.size), fill="#e1e3f7", anchor="rt")
    limit = shell(canvas, screen, tablet, item[0])
    lines = [(line1+" "+line2, "white")] if tablet else [(line1, "white"), (line2, accent)]
    point = 140 if tablet else round(w * 0.095)
    while True:
        title = ImageFont.truetype(FONT, point, index=1)
        if max(title.getlength(line) for line, _ in lines) <= w - 2*margin:
            break
        point -= 1
    y = (limit + 115 - len(lines)*point)//2
    for line, color in lines:
        draw.text((margin-4, y), line, font=title, fill=color, anchor="lt")
        assert draw.textbbox((margin-4, y), line, font=title, anchor="lt")[3] < limit-24
        y += point + 2
    return canvas


def sheet(rows, path, width):
    height = sum(round(width * h / w) for _, (w, h) in rows)
    out = Image.new("RGB", (width*len(rows[0][0]), height), "#10131a")
    y = 0
    for files, (w, h) in rows:
        dy = round(width*h/w)
        for i, file in enumerate(files):
            with Image.open(file) as im:
                out.paste(im.resize((width, dy), Image.Resampling.LANCZOS), (i*width, y))
        y += dy
    out.save(ROOT/path, quality=95, subsampling=0)


def main():
    exports, sources, rows = [], {}, {}
    for folder, size in SIZES.items():
        tablet, watch = "ipad" in folder, folder.startswith("watch")
        raw = "raw-"+folder if watch else "raw-ipad-13" if tablet else "raw"
        outputs = []
        (ROOT/folder).mkdir(exist_ok=True)
        for index, item in enumerate(STORY):
            name = WATCH[index] if watch else item[int(tablet)]
            source = ROOT/raw/(name+".png")
            sid = raw+"-"+name
            sources[sid] = dict(id=sid, path=str(source.relative_to(ROOT)), sha256=digest(source),
                                kind="app-capture", privacy_reviewed=True, rights="Project UI and fictional test data",
                                app_build="2.5.5 (17) local QA revision, Debug", device=DEVICES[raw], captured_on=DATE)
            original = capture(source)
            if watch:
                rendered = original
                stem = "03-sets-rest" if index == 2 else name.removeprefix("store-")
            else:
                rendered = compose(original, item, size, tablet)
                stem = item[2]
            assert rendered.mode == "RGB" and rendered.size == size
            dest = ROOT/folder/(stem+".png")
            rendered.save(dest, compress_level=7, pnginfo=srgb_info())
            outputs.append(dest)
            exports.append(dict(path=str(dest.relative_to(ROOT)), sha256=digest(dest), target="app-store-screenshot",
                                device=folder, locale="en-US", width=size[0], height=size[1], format="PNG", opaque=True,
                                mode="RGB", color_profile="sRGB", sources=[sid]))
        rows[folder] = (outputs, size)
    sheet([rows[k] for k in ("final", "final-6.5", "final-medium")], "contact-sheet.jpg", 245)
    sheet([(rows["final-ipad-13"][0][i:i+3], SIZES["final-ipad-13"]) for i in (0, 3)], "contact-sheet-ipad.jpg", 520)
    sheet([rows[k] for k in ("watch-46mm", "watch-ultra-49mm")], "contact-sheet-watch.jpg", 325)
    manifest = dict(version=1, app="Pace & Plates", release="2.5.5", build=17,
                    spec=dict(verified_on=DATE, url=SPEC, section="Required device sizes, iPhone, iPad and Apple Watch, portrait"),
                    renderer="Pillow "+PIL.__version__, font=FONT, font_sha256=digest(Path(FONT)),
                    storyboard=STORY, phone_visible_heights=VISIBLE, dimensions=SIZES, sources=list(sources.values()), exports=exports)
    (ROOT/"manifest.json").write_text(json.dumps(manifest, indent=2)+"\n")


def srgb_info():
    from PIL.PngImagePlugin import PngInfo
    info = PngInfo()
    info.add(b"sRGB", b"\0")
    return info


if __name__ == "__main__":
    main()
