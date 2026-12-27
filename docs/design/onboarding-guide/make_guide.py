"""Makes the guide of the patient onboarding (product owner, 2026-12-26).

    python make_guide.py            into apps/mobile_patient/assets/onboarding
    python make_guide.py <folder>   somewhere else, with a sheet to look at

She is the woman of the Care app's first peer onboarding (source/): the open palm
(onboarding_peer_4) and the thumb up (onboarding_peer_1). Here she is cut out,
drawn at twice the size with crisp lines, and given the same colours in both
poses. Her own eyelids and lips are moved to make her blink and talk; those
parts are kept as small pictures that the app lays over her face."""
import os
import sys

import numpy as np
from PIL import Image, ImageDraw, ImageFilter

HERE = os.path.dirname(os.path.abspath(__file__))
APPS = os.path.join(HERE, '..', '..', '..', 'apps')
SOURCE = os.path.join(HERE, 'source')
UP = 2      # the finished picture against the source
INK = (8, 6, 6)
LUMA = np.array([.299, .587, .114], np.float32)

# picture, box of her in it, a clear border
POSES = {'palm': ('4', (0, 60, 700, 605)), 'thumb': ('1', (0, 90, 590, 683))}


# ---- cutting out -----------------------------------------------------------
def label(m):
    """numbers the connected areas of a mask, row by row"""
    h, w = m.shape
    parent = [0]

    def find(a):
        while parent[a] != a:
            parent[a] = parent[parent[a]]
            a = parent[a]
        return a
    rows, before = [], []
    for y in range(h):
        d = np.diff(np.r_[0, m[y].astype(np.int8), 0])
        now, j = [], 0
        for a, b in zip(np.flatnonzero(d == 1).tolist(), np.flatnonzero(d == -1).tolist()):
            while j < len(before) and before[j][1] <= a:
                j += 1
            k, r = j, 0
            while k < len(before) and before[k][0] < b:
                q = find(before[k][2])
                if r and q != r:
                    parent[max(q, r)] = min(q, r)
                    r = min(q, r)
                elif not r:
                    r = q
                k += 1
            if not r:
                r = len(parent)
                parent.append(r)
            now.append((a, b, r))
        rows.append(now)
        before = now
    out = np.zeros((h, w), np.int32)
    for y, row in enumerate(rows):
        for a, b, r in row:
            out[y, a:b] = find(r)
    return out


def largest(m):
    n = label(m)
    count = np.bincount(n.ravel())
    count[0] = 0
    return n == count.argmax()


def blur(m, s):
    return np.asarray(Image.fromarray((m * 255).astype(np.uint8)).filter(ImageFilter.GaussianBlur(s))).astype(np.float32) / 255


def cut(name):
    """her colours and her shape, UP times the size of the source"""
    number, box = POSES[name]
    im = Image.open(os.path.join(SOURCE, f'onboarding_peer_{number}.webp')).convert('RGB').crop(box)
    k = 4
    a = np.asarray(im.resize((im.width * k, im.height * k), Image.LANCZOS)).astype(np.float32)
    r, g, b = a[..., 0], a[..., 1], a[..., 2]
    y = a @ LUMA
    skin = (r > 95) & (g < r * .70) & (b < r * .52) & (y < 165)
    leaf = (g > r * 1.35) & (g > b * 1.05)
    areas = label(((y > 88) & ~skin) | leaf)
    back = np.zeros(y.shape, bool)
    for e in set(np.unique(np.r_[areas[0], areas[-1], areas[:, 0], areas[:, -1]])) - {0}:
        m = areas == e
        c = a[m].mean(0)
        if not (c[2] > c[1] * 1.5 and c[0] > c[1] * 1.3):     # her shirt reaches the border too
            back |= m
    if name == 'thumb':
        # the light rims of her arms run out of the picture below: close those
        # thin gaps, and clear the small gap between her arm and her side
        zone = np.zeros(back.shape, bool)
        zone[430 * k:, 506 * k:] = zone[430 * k:, 60 * k:140 * k] = True
        left = ~back
        right = left.copy()
        for _ in range(3 * k):
            left[:, 1:] |= left[:, :-1]
            right[:, :-1] |= right[:, 1:]
        back &= ~(zone & left & right)
        gap = np.zeros(back.shape, bool)
        gap[425 * k:, 452 * k:504 * k] = True
        back |= gap & (y > 120) & ~skin & ~((r > g * 1.4) & (b > g * 1.4))
    her = largest(~back)
    her = largest(blur(her, .9 * k) > .5)          # a smooth outline
    alpha = blur(her, .42 * k)
    size = (im.width * UP, im.height * UP)
    alpha = np.asarray(Image.fromarray((alpha * 255).astype(np.uint8)).resize(size, Image.LANCZOS)).astype(np.float32) / 255
    colour = crisp(np.asarray(im.resize(size, Image.LANCZOS)).astype(np.float32))
    # her outline is ink: none of the old background may stay at its edge
    solid = Image.fromarray(((alpha > .97) * 255).astype(np.uint8)).filter(ImageFilter.MinFilter(5))
    rim = (alpha > 0) & (np.asarray(solid) == 0)
    rim[-6 * UP:] = False
    light = colour @ LUMA
    fix = rim & (light > 34)
    colour[fix] *= (34 / np.maximum(light[fix], 1))[:, None]
    return colour, alpha


def crisp(a, turns=7):
    """sharp lines after enlarging: a shock filter, steered by the brightness"""
    def smooth(v, s):
        return sum(shift(v, i, j) for i in range(-s, s + 1) for j in range(-s, s + 1)) / (2 * s + 1) ** 2

    def shift(v, dx, dy):
        return np.roll(np.roll(v, dy, 0), dx, 1)
    a = a.copy()
    for _ in range(turns):
        y = smooth(smooth(a @ LUMA, 1), 1)
        bend = shift(y, 1, 0) + shift(y, -1, 0) + shift(y, 0, 1) + shift(y, 0, -1) - 4 * y
        s = np.clip(bend / 1.5, -1, 1)[..., None]
        hi = np.maximum.reduce([shift(a, 1, 0), shift(a, -1, 0), shift(a, 0, 1), shift(a, 0, -1), a])
        lo = np.minimum.reduce([shift(a, 1, 0), shift(a, -1, 0), shift(a, 0, 1), shift(a, 0, -1), a])
        a += .30 * np.where(s > 0, (lo - a) * s, (hi - a) * -s)
    return a.clip(0, 255)


# ---- the same woman in both poses ------------------------------------------
def patch_mean(a, box):
    x0, y0, x1, y1 = [v * UP for v in box]
    return np.median(a[y0:y1, x0:x1].reshape(-1, 3), 0)


def same_colours(thumb, palm):
    """her skin and shirt as in the palm picture; black and white stay"""
    pairs = [((300, 110, 340, 130), (215, 95, 255, 110)), ((290, 420, 370, 470), (230, 420, 320, 470))]
    src = np.array([[0, 0, 0, 1], [255, 255, 255, 1]] + [[*patch_mean(thumb, t), 1] for t, _ in pairs], np.float32)
    dst = np.array([[0, 0, 0], [255, 255, 255]] + [patch_mean(palm, p) for _, p in pairs], np.float32)
    m = np.linalg.solve(src, dst)
    return (thumb @ m[:3] + m[3]).clip(0, 255)


def dark_hair(a):
    """the thumb picture has golden strands, the palm picture has not"""
    y = a @ LUMA
    light = y > 62
    n = label(light)
    count = np.bincount(n.ravel())
    hair = Image.new('1', (a.shape[1], a.shape[0]))
    ImageDraw.Draw(hair).polygon([(x * UP, y_ * UP) for x, y_ in ((150, 10), (290, 0), (345, 25), (352, 48), (330, 46), (268, 70), (250, 100), (235, 170), (208, 165), (196, 205), (212, 260), (246, 262), (250, 320), (180, 335), (135, 352), (75, 420), (60, 593), (0, 593), (0, 300), (100, 120))], fill=1)
    hair = np.asarray(hair)
    inside = np.bincount(n.ravel(), hair.ravel())
    strand = (count < 5200) & (inside > count * .9)
    strand[0] = False
    m = blur(strand[n], 1.1)[..., None]
    m = np.maximum(m, (strand[n] & light)[..., None])
    grey = (y[..., None] * .42 + 6) * np.array([.98, .97, 1.04], np.float32)
    return a * (1 - m) + grey * m


def clean_badge(a):
    """the thumb picture has scribbles on the name badge"""
    x0, y0, x1, y1 = [v * UP for v in (383, 455, 436, 486)]
    part = a[y0:y1, x0:x1]
    yellow = np.median(part[(part[..., 0] > 200) & (part[..., 2] < 90)], 0)
    im = Image.fromarray(a.astype(np.uint8))
    ImageDraw.Draw(im).polygon([(x * UP, y * UP) for x, y in ((391, 465), (425, 459.5), (427.5, 473.5), (394, 479.5))], fill=tuple(int(v) for v in yellow))
    return np.asarray(im).astype(np.float32)


# ---- blinking and talking --------------------------------------------------
# All in pixels of the source, measured on her face.
FACES = {
    'palm': dict(
        eyes=(218, 124, 360, 182), mouth=(252, 196, 348, 284),
        near=dict(top=[(233, 160), (240, 149.5), (247, 146.3), (255, 145), (262, 147), (268, 152), (272, 158), (274.6, 164)],
                  low=[(231, 165.5), (237, 168.6), (244, 171.6), (251, 172.4), (259, 171), (267, 168), (274.6, 165)]),
        far=dict(top=[(316.6, 154), (317, 144), (321, 135.5), (327, 131), (334, 129.4), (340, 131), (345, 135), (347.5, 139)],
                 low=[(316.6, 154), (320, 158), (326, 159.4), (333, 158), (340, 153.5), (344.5, 147), (347, 141)]),
        lid=(236, 176, 250, 181),
        lips=dict(top=[(262, 221), (274, 224), (290, 224), (300, 223.2), (310, 222), (320, 220.3), (329, 217.4), (339, 209)],
                  low=[(262, 221), (274, 225.6), (280, 230.6), (290, 234.6), (300, 236.4), (310, 236), (320, 232.6), (326, 227.6), (330, 219.4), (339, 209)],
                  chin=(253, 279))),
    'thumb': dict(
        eyes=(284, 138, 412, 192), mouth=(314, 206, 402, 290),
        near=dict(top=[(297, 170.5), (301, 164.5), (308, 160), (315, 158.6), (323, 159), (330, 163.8), (335, 170), (337, 175)],
                  low=[(295, 176.4), (300, 179.4), (306, 182.6), (313, 183.4), (322, 182), (331, 178.6), (337, 175.6)]),
        far=dict(top=[(373.4, 164), (375, 155), (380, 148.4), (386, 144.8), (392, 143.4), (397, 146), (400, 150)],
                 low=[(373.4, 164), (377, 168), (383, 169), (391, 166.4), (396, 160.6), (399, 153)]),
        lid=(300, 186, 314, 191),
        lips=dict(top=[(322, 232.5), (336, 237), (350, 236), (360, 234.6), (370, 233), (384, 229.6), (394, 219)],
                  low=[(322, 232.5), (336, 239), (345, 243.6), (355, 246), (365, 246.6), (375, 244), (381, 239.6), (385, 233), (394, 219)],
                  chin=(262, 284))),
}


def curve(points, x):
    p = np.array(points, float)
    # a soft curve through the measured points
    t = np.linspace(p[0, 0], p[-1, 0], 240)
    y = np.interp(t, p[:, 0], p[:, 1])
    k = np.hanning(21)
    y = np.convolve(np.pad(y, 10, mode='edge'), k / k.sum(), 'valid')
    return np.interp(x, t, y)


FINE = 3    # painting is done this much larger again


def zoomed(a, box):
    x0, y0, x1, y1 = [v * UP for v in box]
    part = Image.fromarray(a[y0:y1, x0:x1].clip(0, 255).astype(np.uint8))
    return part.resize((part.width * FINE, part.height * FINE), Image.LANCZOS)


def lids(a, face, shut):
    """her eyelids lowered by the share [shut]"""
    f = FACES[face]
    box = f['eyes']
    im = zoomed(a, box)
    d = ImageDraw.Draw(im)
    k = UP * FINE
    at = lambda x, y: ((x - box[0]) * k, (y - box[1]) * k)
    skin = tuple(int(v) for v in patch_mean(a, f['lid']))
    for eye, thick in ((f['near'], 4.3), (f['far'], 3.9)):
        x = np.linspace(max(eye['top'][0][0], eye['low'][0][0]), min(eye['top'][-1][0], eye['low'][-1][0]), 90)
        top, low = curve(eye['top'], x), curve(eye['low'], x)
        edge = top + (low - top) * shut - .8 * shut
        # the lid, from just under its fold
        d.polygon([at(*p) for p in zip(x, top - 1.5)] + [at(*p) for p in zip(x[::-1], edge[::-1])], fill=skin)
        d.line([at(px, py - .6) for px, py in zip(x, top)], fill=skin, width=int(2.2 * k), joint='curve')
        # and its lashes
        for i, (px, py) in enumerate(zip(x, edge)):
            t = i / (len(x) - 1)
            t = t if eye is f['near'] else 1 - t
            w = thick * (1 - .45 * t ** 3) * (1 - .18 * shut) * k / 2
            cx, cy = at(px, py)
            d.ellipse([cx - w, cy - w, cx + w, cy + w], fill=INK)
    return im.resize((im.width // FINE, im.height // FINE), Image.LANCZOS)


def lips(a, face, shut):
    """her mouth closed by the share [shut], or opened further below zero"""
    f = FACES[face]
    box, l = f['mouth'], f['lips']
    im = zoomed(a, box)
    k = UP * FINE
    v = np.asarray(im).astype(np.float32)
    h, w = v.shape[:2]
    Y, X = np.mgrid[0:h, 0:w].astype(np.float32)
    X, Y = X / k + box[0], Y / k + box[1]
    row = X[0]
    top, low = curve(l['top'], row), curve(l['low'], row)
    open_ = np.maximum(low - top, 0)
    soft = np.convolve(np.pad(open_, 3 * k, mode='edge'), np.hanning(6 * k + 1) / np.hanning(6 * k + 1).sum(), 'valid')
    move = np.minimum(soft, open_ + .9) * shut if shut > 0 else soft * shut     # up is positive
    move = np.where((row > l['top'][0][0]) & (row < l['top'][-1][0]), move, 0)
    a0, a1 = l['chin']
    fade = np.clip((Y - a0) / (a1 - a0), 0, 1)
    fade = 1 - fade * fade * (3 - 2 * fade)
    below = Y + move * fade
    if shut > 0:
        left = np.maximum(open_ - move, .05)
        inner = top + (Y - top) * np.maximum(open_, .05) / left
        s = np.where(Y <= top, Y, np.where(Y < top + left, inner, below))
    else:
        s = np.where(Y <= low, Y, np.where(Y < low - move, low, below))
    y = np.clip((s - box[1]) * k, 0, h - 1.01)
    i = y.astype(int)
    t = (y - i)[..., None]
    c = np.arange(w)[None, :].repeat(h, 0)
    r = v[i, c] * (1 - t) + v[i + 1, c] * t
    im = Image.fromarray(r.clip(0, 255).astype(np.uint8))
    if shut >= 1:
        # her lips meet in one line
        d = ImageDraw.Draw(im)
        x = np.linspace(l['top'][1][0] - 6, l['top'][-2][0] + 3, 120)
        for i, (px, py) in enumerate(zip(x, curve(l['top'], x) - .1)):
            t = i / 119
            q = (.7 + 1.0 * np.sin(np.pi * min(1, t * 1.25 + .1)) ** .6 if t < .72 else 1.5) * k
            cx, cy = (px - box[0]) * k, (py - box[1]) * k
            d.ellipse([cx - q, cy - q, cx + q, cy + q], fill=INK)
    if shut < 0:
        # under her teeth it is dark, with the tongue at the bottom
        d = ImageDraw.Draw(im)
        at = lambda x, y_: ((x - box[0]) * k, (y_ - box[1]) * k)
        x = np.linspace(l['low'][1][0] + 3, l['low'][-2][0] - 1.5, 80)
        t0, t1 = curve(l['low'], x) - 2.2, curve(l['low'], x) - np.interp(x, row, move) - .6
        d.polygon([at(*p) for p in zip(x, t0)] + [at(*p) for p in zip(x[::-1], t1[::-1])], fill=(72, 16, 14))
        m = slice(18, 66)
        d.polygon([at(*p) for p in zip(x[m], (t1 - 2.4 * np.sin(np.linspace(0, np.pi, 80)))[m])] + [at(*p) for p in zip(x[m][::-1], t1[m][::-1])], fill=(206, 84, 72))
        for px, py in zip(x, t1):
            cx, cy = at(px, py + .5)
            q = 1.25 * k
            d.ellipse([cx - q, cy - q, cx + q, cy + q], fill=INK)
    return im.resize((im.width // FINE, im.height // FINE), Image.LANCZOS)


EYES = {'half': .52, 'shut': 1.}
MOUTH = {'closed': 1., 'small': .5, 'open': -.42}


def main():
    out = sys.argv[1] if len(sys.argv) > 1 else os.path.join(APPS, 'mobile_patient', 'assets', 'onboarding')
    os.makedirs(out, exist_ok=True)
    (palm, palm_a), (thumb, thumb_a) = cut('palm'), cut('thumb')
    thumb = clean_badge(dark_hair(same_colours(thumb, palm)))
    for name, colour, alpha in (('palm', palm, palm_a), ('thumb', thumb, thumb_a)):
        whole = Image.fromarray(np.dstack([colour, alpha * 255]).clip(0, 255).astype(np.uint8), 'RGBA')
        whole.save(os.path.join(out, f'guide_{name}.webp'), 'WEBP', quality=90, alpha_quality=95, method=6)
        f = FACES[name]
        eyes = [lids(colour, name, s) for s in EYES.values()]
        mouth = [lips(colour, name, s) for s in MOUTH.values()]
        # one sheet: the eyes above each other, the mouths beside each other below
        sheet = Image.new('RGBA', (max(eyes[0].width, sum(m.width for m in mouth)), eyes[0].height * len(eyes) + mouth[0].height))
        shape = lambda part: whole.crop([v * UP for v in part]).getchannel('A')
        for i, e in enumerate(eyes):
            e.putalpha(shape(f['eyes']))
            sheet.paste(e, (0, i * e.height))
        for i, m in enumerate(mouth):
            m.putalpha(shape(f['mouth']))
            sheet.paste(m, (i * m.width, eyes[0].height * len(eyes)))
        sheet.save(os.path.join(out, f'guide_{name}_face.webp'), 'WEBP', quality=92, method=6)
        print(name, whole.size, 'eyes', f['eyes'], 'mouth', f['mouth'], 'sheet', sheet.size)
        if len(sys.argv) > 1:
            looks = [(None, None), ('half', None), ('shut', None), (None, 'closed'), (None, 'small'), (None, 'open'), ('shut', 'closed'), ('half', 'open')]
            face = (150, 60, 400, 310) if name == 'palm' else (220, 60, 470, 310)
            view = Image.new('RGB', (4 * 500, 2 * 500), '#f6a040')
            for i, (e, m) in enumerate(looks):
                p = whole.copy()
                if e:
                    p.paste(eyes[list(EYES).index(e)], (f['eyes'][0] * UP, f['eyes'][1] * UP), whole.crop([v * UP for v in f['eyes']]).getchannel('A'))
                if m:
                    p.paste(mouth[list(MOUTH).index(m)], (f['mouth'][0] * UP, f['mouth'][1] * UP), whole.crop([v * UP for v in f['mouth']]).getchannel('A'))
                q = p.crop([v * UP for v in face])
                view.paste(q, ((i % 4) * 500, (i // 4) * 500), q)
            view.save(os.path.join(out, f'view_{name}.png'))
            back = Image.new('RGB', whole.size, '#f6a040')
            back.paste(whole, (0, 0), whole)
            back.save(os.path.join(out, f'whole_{name}.png'))


if __name__ == '__main__':
    main()
