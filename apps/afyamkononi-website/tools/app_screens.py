"""Turn the rendered app screens into the website's pictures.

    gh run download <run id> --dir <new empty folder>
    python apps/afyamkononi-website/tools/app_screens.py <that folder>

The renders come from .github/workflows/website-screenshots.yml, which draws
the real Flutter screens with invented sample content. Look at every one
before running this. It writes assets/app/<name>.png and .webp at the sizes
index.html expects and puts the three Home renders into the phones of
three-apps-mockup-cutout, whose frames, shadows and transparency stay as they
are. A screen with no render keeps its current picture. Needs Pillow.
"""
import glob
import math
import os
import sys

from PIL import Image, ImageChops, ImageDraw

APP = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'assets', 'app'))
SIZE = (540, 1200)
BEZEL = (8, 9, 11)  # the frames' own black, around every screen
SS = 4  # supersampling for clean edges

# Each phone's screen in three-apps-mockup-cutout, measured from the picture:
# top-left corner, width, height, tilt in degrees, corner radius, camera island
# (left, top, right, bottom) in screen pixels, and the columns not hidden
# behind the centre phone.
PHONES = {
    'mockup-peer': ((14.12, 141.37), 418.45, 1033.71, -15.16, 51, (149, 19, 278.5, 60.5), (0, 524)),
    'mockup-doctor': ((1190.92, 30.42), 420.97, 1034.95, 15.26, 51, (150, 19, 280.5, 60), (1086, 1612)),
    'mockup-patient': ((546.5, 25.5), 516, 1107, 0, 65, (184, 21, 343, 64), (0, 1612)),
}


def save(image, name):
    image.save(os.path.join(APP, name + '.png'), optimize=True)
    image.save(os.path.join(APP, name + '.webp'), quality=88, method=6)


def place(canvas, screen, spec):
    (x0, y0), w, h, tilt, radius, island, (left, right) = spec
    cos, sin = math.cos(math.radians(tilt)), math.sin(math.radians(tilt))
    big = (canvas.width * SS, canvas.height * SS)

    def warp(image, resample, pad=0):
        """Lays [image], the whole phone screen plus [pad] around it, onto the canvas."""
        kx, ky = image.width / (w + 2 * pad), image.height / (h + 2 * pad)
        return image.transform(big, Image.AFFINE, (
            cos * kx / SS, sin * kx / SS, (pad - cos * x0 - sin * y0) * kx,
            -sin * ky / SS, cos * ky / SS, (pad + sin * x0 - cos * y0) * ky,
        ), resample).resize(canvas.size, Image.LANCZOS if image.mode == 'RGB' else Image.BOX)

    def shape(grow, hole):
        """The rounded screen, [grow] pixels larger, with or without the island cut out."""
        pad = 4
        mask = Image.new('L', (round((w + 2 * pad) * SS), round((h + 2 * pad) * SS)), 0)
        draw = ImageDraw.Draw(mask)
        draw.rounded_rectangle([v * SS for v in (pad - grow, pad - grow, pad + w + grow, pad + h + grow)],
                               (radius + grow) * SS, fill=255)
        if hole:
            box = [(v + pad) * SS for v in island]
            draw.rounded_rectangle(box, (box[3] - box[1]) / 2, fill=0)
        return warp(mask, Image.BILINEAR, pad)

    visible = Image.new('L', canvas.size, 0)
    ImageDraw.Draw(visible).rectangle((left, 0, right - 1, canvas.height), fill=255)
    rgb = canvas.convert('RGB')
    rgb.paste(BEZEL, (0, 0), ImageChops.multiply(shape(1.5, False), visible))
    rgb.paste(warp(screen, Image.BICUBIC), (0, 0), ImageChops.multiply(shape(0, True), visible))
    rgb.putalpha(canvas.getchannel('A'))
    return rgb


def main(folder):
    renders = {os.path.splitext(os.path.basename(f))[0]: f
               for f in glob.glob(os.path.join(folder, '**', '*.png'), recursive=True)}
    for name, path in sorted(renders.items()):
        if name in PHONES or not os.path.isfile(os.path.join(APP, name + '.png')):
            continue
        save(Image.open(path).convert('RGB').resize(SIZE, Image.LANCZOS), name)
        print('wrote', name)
    if all(name in renders for name in PHONES):
        canvas = Image.open(os.path.join(APP, 'three-apps-mockup-cutout.png')).convert('RGBA')
        for name, spec in PHONES.items():
            canvas = place(canvas, Image.open(renders[name]).convert('RGB'), spec)
        save(canvas, 'three-apps-mockup-cutout')
        print('wrote three-apps-mockup-cutout')


if __name__ == '__main__':
    if len(sys.argv) != 2 or not os.path.isdir(sys.argv[1]):
        sys.exit(__doc__)
    main(sys.argv[1])
