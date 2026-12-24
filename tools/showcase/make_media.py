# Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.
"""Draws the showcase's pictures into tools/showcase/media (needs Pillow).

Portraits are cropped from the apps' own illustrations. The prescription and
the lab form are drawn here and marked SAMPLE: no real person, clinic or
medicine plan is behind them.
"""
import os

from PIL import Image, ImageDraw, ImageFilter, ImageFont

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.join(HERE, '..', '..', 'apps')
OUT = os.path.join(HERE, 'media')
FONTS = 'C:/Windows/Fonts/'


def portrait(source, box, back, name):
    art = Image.open(os.path.join(ROOT, source)).convert('RGBA')
    page = Image.new('RGBA', art.size, back)
    page.alpha_composite(art)
    page.crop(box).convert('RGB').resize((400, 400), Image.LANCZOS).save(os.path.join(OUT, name), quality=88)


def font(name, size):
    return ImageFont.truetype(FONTS + name, size)


def sheet(title, sub):
    page = Image.new('RGB', (1200, 1600), (252, 251, 246))
    d = ImageDraw.Draw(page)
    d.rectangle((0, 0, 1200, 150), fill=(14, 138, 95))
    d.text((60, 34), title, font=font('segoeuib.ttf', 46), fill='white')
    d.text((60, 94), sub, font=font('segoeui.ttf', 28), fill=(220, 245, 233))
    stamp = Image.new('RGBA', page.size, (0, 0, 0, 0))
    ImageDraw.Draw(stamp).text((600, 1130), 'SAMPLE', font=font('segoeuib.ttf', 250), fill=(180, 60, 50, 42), anchor='mm')
    page.paste(stamp.rotate(28, center=(600, 1000)), (0, 0), stamp.rotate(28, center=(600, 1000)))
    return page, d


def photo(page, name):
    """Looks like a phone picture of paper on a table."""
    table = Image.new('RGB', (1320, 1760), (121, 98, 78))
    shadow = Image.new('L', table.size, 0)
    ImageDraw.Draw(shadow).rectangle((70, 90, 1262, 1682), fill=150)
    table.paste((40, 30, 24), (0, 0), shadow.filter(ImageFilter.GaussianBlur(18)))
    table.paste(page, (60, 74))
    table.rotate(1.2, resample=Image.BICUBIC, fillcolor=(121, 98, 78)).resize((990, 1320), Image.LANCZOS).save(os.path.join(OUT, name), quality=82)


def main():
    os.makedirs(OUT, exist_ok=True)
    portrait('mobile_patient/assets/illustrations/home_hero_girl.webp', (110, 0, 600, 490), (216, 240, 250), 'amina.jpg')
    portrait('mobile_patient/assets/illustrations/doctor_consult_hero.webp', (120, 0, 640, 520), (214, 236, 228), 'grace.jpg')
    portrait('mobile_patient/assets/illustrations/peer_navigator_hero.webp', (90, 0, 610, 520), (222, 243, 232), 'joy.jpg')
    portrait('mobile/assets/auth/doctor_portrait.webp', (0, 10, 225, 235), (214, 236, 250), 'kevin.jpg')

    hand, ink = font('Inkfree.ttf', 54), (28, 46, 110)
    page, d = sheet('Umoja Youth Clinic', 'Dr. Grace Otieno, General Practice')
    d.text((60, 210), 'Name:  Sample Patient', font=hand, fill=ink)
    d.text((60, 290), 'Date:   24 / 12 / 2026', font=hand, fill=ink)
    d.text((60, 410), 'Rx', font=font('georgiab.ttf', 110), fill=(20, 30, 28))
    for k, line in enumerate(('Medicine A', '      1 tablet, twice a day, 5 days', 'Medicine B', '      1 tablet at night, if needed', 'Plenty of water and rest')):
        d.text((110, 580 + k * 112), line, font=hand, fill=ink)
        d.line((90, 652 + k * 112, 1110, 652 + k * 112), fill=(205, 214, 210), width=2)
    d.text((700, 1330), 'G. Otieno', font=font('segoesc.ttf', 76), fill=ink)
    d.line((680, 1450, 1110, 1450), fill=(90, 100, 98), width=3)
    d.text((680, 1465), 'Signature', font=font('segoeui.ttf', 28), fill=(90, 100, 98))
    photo(page, 'prescription.jpg')

    page, d = sheet('Laboratory report', 'Umoja Youth Clinic')
    body, bold = font('segoeui.ttf', 36), font('segoeuib.ttf', 36)
    d.text((60, 200), 'Name: Sample Patient', font=body, fill=(30, 40, 38))
    for k, (a, b, c) in enumerate((('Test', 'Result', 'Usual range'), ('Haemoglobin', '13.1 g/dL', '12.0 to 15.5'), ('White cells', '6.4', '4.0 to 11.0'),
                                   ('Platelets', '245', '150 to 400'), ('Creatinine', '71', '50 to 98'))):
        y = 330 + k * 110
        for x, t in ((60, a), (520, b), (840, c)):
            d.text((x, y), t, font=bold if k == 0 else body, fill=(30, 40, 38))
        d.line((60, y + 78, 1140, y + 78), fill=(200, 210, 206), width=2)
    photo(page, 'intake.jpg')


if __name__ == '__main__':
    main()
