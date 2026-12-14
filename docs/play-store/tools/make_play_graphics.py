"""Builds the Google Play listing graphics (docs/play-store/README.md).

Run from the repository root:  python docs/play-store/tools/make_play_graphics.py
Needs Pillow. Inputs: the apps' launcher artwork, logo and font, and the
sample-content captures in
apps/afyamkononi-website/assets/app. Output: docs/play-store/graphics/.
"""

from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter, ImageFont

ROOT = Path(__file__).resolve().parents[3]
OUT = ROOT / "docs" / "play-store" / "graphics"
FONT = ROOT / "apps" / "mobile_patient" / "assets" / "fonts" / "PlusJakartaSans.ttf"
# Sample-content captures also used on afyamkononi.app (fictional people).
SHOTS = ROOT / "apps" / "afyamkononi-website" / "assets" / "app"
RES = "android/app/src/main/res/mipmap-xxxhdpi/ic_launcher_foreground.png"

# App colours (apps/mobile_patient/lib/core/theme/tokens.dart).
PRIMARY = (0, 154, 115)
PRIMARY_DARK = (0, 118, 90)
PRIMARY_LIGHT = (222, 245, 237)
BRAND_TEAL = (23, 96, 122)
TEXT = (16, 33, 43)
TEXT_SUB = (104, 119, 115)
WHITE = (255, 255, 255)

APPS = {
    "patient": {
        "dir": "mobile_patient",
        "name": "AfyaMkononi",
        "tagline": ["HIV prevention, peer support", "and doctor consultations"],
        "note": "English and Kiswahili",
        # The patient screenshots are the illustrated set made on 2026-12-11
        # (graphics/patient-phone-1..6.png); this script does not build them.
        "shots": [],
    },
    "care": {
        "dir": "mobile",
        "name": "AfyaMkononi Care",
        "tagline": ["For doctors and", "peer navigators"],
        "note": "KMPDC verification required for doctors",
        "shots": [
            ("doctor-01-home", "Your day at a glance", "Consultations, availability and quick actions"),
            ("doctor-02-appointments", "Today's consultations", "Video and chat, with what's next in view"),
            ("doctor-03-patient-details", "Context before you start", "The reason for the visit and the patient's notes"),
            ("doctor-04-availability", "Set your own hours", "Open consultation slots 10 minutes at a time"),
            ("doctor-05-qna", "Answer community questions", "Anonymous health questions from patients"),
            ("peer-01-home", "For peer navigators too", "Requests, sessions and chats on one screen"),
            ("peer-03-schedule", "Manage your availability", "Create support slots in a few taps"),
            ("peer-04-chat", "Support that continues", "Chat or call the people you support"),
        ],
    },
}


def font(size, weight="Regular"):
    f = ImageFont.truetype(str(FONT), size)
    f.set_variation_by_name(weight)
    return f


def foreground(app):
    return Image.open(ROOT / "apps" / APPS[app]["dir"] / RES).convert("RGBA")


def icon(app):
    """512 x 512 full-bleed icon: the adaptive icon (white background +
    foreground) as Play shows it; Play applies its own mask."""
    art = foreground(app).resize((512, 512), Image.LANCZOS)
    canvas = Image.new("RGBA", (512, 512), WHITE + (255,))
    canvas.alpha_composite(art)
    canvas.convert("RGB").save(OUT / f"{app}-icon-512.png", optimize=True)


def gradient(size, top, bottom):
    w, h = size
    img = Image.new("RGB", size)
    draw = ImageDraw.Draw(img)
    for x in range(w):
        t = x / (w - 1)
        draw.line([(x, 0), (x, h)], fill=tuple(round(a + (b - a) * t) for a, b in zip(top, bottom)))
    return img


def feature(app):
    """1024 x 500 feature graphic. Content kept inside the central safe area."""
    spec = APPS[app]
    img = gradient((1024, 500), PRIMARY, BRAND_TEAL).convert("RGBA")
    # Logo on a white disc.
    disc = Image.new("RGBA", (300, 300), (0, 0, 0, 0))
    ImageDraw.Draw(disc).ellipse((0, 0, 299, 299), fill=WHITE + (255,))
    art = foreground(app)
    art = art.crop(art.getbbox())
    art.thumbnail((200, 200), Image.LANCZOS)
    disc.alpha_composite(art, ((300 - art.width) // 2, (300 - art.height) // 2))
    shadow = Image.new("RGBA", (340, 340), (0, 0, 0, 0))
    ImageDraw.Draw(shadow).ellipse((20, 26, 320, 326), fill=(0, 0, 0, 70))
    img.alpha_composite(shadow.filter(ImageFilter.GaussianBlur(12)), (70, 80))
    img.alpha_composite(disc, (90, 100))
    draw = ImageDraw.Draw(img)
    x = 440
    title = font(58 if len(spec["name"]) > 12 else 66, "ExtraBold")
    draw.text((x, 120), spec["name"], font=title, fill=WHITE)
    body = font(34, "SemiBold")
    y = 215
    for line in spec["tagline"]:
        draw.text((x, y), line, font=body, fill=WHITE)
        y += 46
    draw.text((x, y + 22), spec["note"], font=font(24, "Medium"), fill=(220, 240, 235))
    img.convert("RGB").save(OUT / f"{app}-feature-1024x500.png", optimize=True)


def rounded(img, radius):
    mask = Image.new("L", img.size, 0)
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, img.width - 1, img.height - 1), radius, fill=255)
    out = img.convert("RGBA")
    out.putalpha(mask)
    return out


def phone(app, index, name, title, subtitle):
    """1080 x 1920 (9:16) screenshot: caption on top, capture below."""
    canvas = Image.new("RGBA", (1080, 1920), PRIMARY_LIGHT + (255,))
    draw = ImageDraw.Draw(canvas)
    draw.text((540, 120), title, font=font(68, "ExtraBold"), fill=PRIMARY_DARK, anchor="mm")
    draw.text((540, 205), subtitle, font=font(38, "Medium"), fill=TEXT_SUB, anchor="mm")
    shot = Image.open(SHOTS / f"{name}.png").convert("RGB")
    target_h = 1920 - 300 - 70
    target_w = round(shot.width * target_h / shot.height)
    if target_w > 900:
        target_w, target_h = 900, round(shot.height * 900 / shot.width)
    shot = rounded(shot.resize((target_w, target_h), Image.LANCZOS), 44)
    x, y = (1080 - target_w) // 2, 300
    shadow = Image.new("RGBA", (target_w + 80, target_h + 80), (0, 0, 0, 0))
    ImageDraw.Draw(shadow).rounded_rectangle((40, 50, target_w + 40, target_h + 40), 44, fill=(16, 33, 43, 60))
    canvas.alpha_composite(shadow.filter(ImageFilter.GaussianBlur(18)), (x - 40, y - 40))
    canvas.alpha_composite(shot, (x, y))
    canvas.convert("RGB").save(OUT / f"{app}-phone-{index}-{name}.png", optimize=True)


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    for app, spec in APPS.items():
        icon(app)
        feature(app)
        for i, shot in enumerate(spec["shots"], start=1):
            phone(app, i, *shot)
    for f in sorted(OUT.iterdir()):
        with Image.open(f) as im:
            print(f"{f.name}: {im.size[0]}x{im.size[1]} {im.mode}, {f.stat().st_size // 1024} KB")


if __name__ == "__main__":
    main()
