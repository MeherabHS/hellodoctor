"""Draws the Google Play phone pictures and feature graphics of both apps.

    python docs/play-store/tools/store_pictures.py <app screens> <output> [patient|care]

Run it from the repo root. The app screens are the artifact of
.github/workflows/website-screenshots.yml, all .png files in one folder: the
real screens with invented people. Look at every one first. A status-bar time
given below (time=...) has to fit the times on its screen.

One landscape runs through each set, in the style of the Patient app's
onboarding (onboarding_scene.dart), so neighbouring pictures join up in the
store. The script prints the weakest contrast behind each headline and line;
keep both at 4.5 or more. Needs Pillow and Playwright; BROWSER may name a
Chromium to use.
"""
import base64, html, io, os, random, sys
from PIL import Image
from playwright.sync_api import sync_playwright

ROOT = os.environ.get('REPO') or os.getcwd()
RAW, OUT = sys.argv[1], sys.argv[2]
ONLY = sys.argv[3].split(',') if len(sys.argv) > 3 else None
W, H = 1080, 1920
A = ROOT + '/apps/'

def data(path, size=None):
    image = Image.open(path)
    if size: image = image.resize(size, Image.LANCZOS)
    b = io.BytesIO(); image.save(b, 'PNG'); return 'data:image/png;base64,' + base64.b64encode(b.getvalue()).decode()

FONT = 'data:font/ttf;base64,' + base64.b64encode(open(A + 'mobile_patient/assets/fonts/PlusJakartaSans.ttf', 'rb').read()).decode()

# ── The landscape ─────────────────────────────────────────────────────────
INK, GOLD, HILL, EDGE = '#1D0F0A', '#FFC23C', '#0B4F34', '#0F6A45'

def leaves(rise, wide, tall):
    r, out = random.Random(4), ''
    for i in range(13):
        t = i / 6 - 1
        out += f'<ellipse cx="{t*88*wide:.1f}" cy="{-112+rise-20*(1-t*t)*wide+r.random()*6-3:.1f}" rx="{22*(1.12-.45*abs(t)):.1f}" ry="{tall*(1.1-.4*abs(t)):.1f}"/>'
    return out

ACACIA = (f'<g fill="none" stroke="{INK}" stroke-width="6" stroke-linecap="round"><path d="M-5 0C-3-30-8-48-3-66C-14-84-34-94-52-104M-3-66C2-86 6-98 8-112M-2-60C14-80 36-90 58-102M-20-89C-26-98-30-104-32-112M26-85C32-94 34-102 36-112"/></g>'
          f'<path fill="{INK}" d="M-9 1C-5-20-9-42-5-62L1-62C2-40 2-20 8 1Z"/><g fill="#1F3B1C">{leaves(0,1,12.5)}<ellipse cx="0" cy="-114" rx="84" ry="9"/></g><g fill="#3F6B27">{leaves(-9,.84,7.5)}</g>')

def tree(x, y, k): return f'<g transform="translate({x} {y}) scale({k})">{ACACIA}</g>'

def birds(x, y, k=1.0):
    out = ''
    for dx, dy, s in ((0, 0, 1), (84, -45, .75), (150, 12, .6)):
        s *= k * 3
        out += f'<path d="M{x+dx*k-9*s:.0f} {y+dy*k-3*s:.0f}q{5*s:.1f} {-5*s:.1f} {9*s:.1f} {3*s:.1f}q{4*s:.1f} {-8*s:.1f} {9*s:.1f} {-3*s:.1f}" stroke-width="{2.3*s:.1f}"/>'
    return f'<g fill="none" stroke="{INK}" stroke-linecap="round" stroke-linejoin="round">{out}</g>'

# Mount Kenya, giraffes and Nairobi with the KICC tower.
def mount(x,y,k,rock,shade,snow):
    return (f'<g transform="translate({x} {y}) scale({k})"><path fill="{rock}" d="M-620 0C-480-40-380-120-300-190L-236-232-196-222-140-300-96-330-66-392-44-374-20-452 0-470 14-436 34-448 62-380 92-352 118-300 170-262 214-206 300-150C390-90 480-30 620 0Z"/>'
            f'<path fill="{shade}" d="M0-470 14-436 34-448 62-380 92-352 118-300 170-262 214-206 300-150C390-90 480-30 620 0H120C80-60 96-120 60-170 84-220 30-260 44-310 6-350 26-400 0-470Z"/>'
            f'<path fill="{snow}" d="M0-470-20-452-44-374-66-392-96-330-128-306-92-290-70-318-52-276-24-320-8-268 16-316 34-280 52-322 74-292 96-310 118-300 92-352 62-380 34-448 14-436Z"/></g>')

GIRAFFE=('M-6 0C-4-34-8-66-12-92C-22-100-24-120-14-134C2-150 24-150 40-166C54-184 62-226 72-262C74-272 78-280 84-286L82-300 87-301 90-289 95-290 95-303 100-302 100-288C110-284 122-274 128-266C130-261 126-257 120-258L104-262C98-262 96-258 95-252C88-216 82-178 74-150C70-136 68-126 66-112C66-76 70-38 72 0H62C60-36 54-70 50-96C36-90 18-90 6-94C6-62 6-30 4 0Z',
         'M-12-126C-22-114-24-96-22-76L-26-62-19-64-18-78C-19-94-16-108-8-116Z')
def giraffe(x,y,k,flip=1,c=INK): return f'<g transform="translate({x} {y}) scale({k*flip} {k})" fill="{c}">'+''.join(f'<path d="{d}"/>' for d in GIRAFFE)+'<path d="M8-100C10-62 16-34 18 0H26C24-36 26-70 28-100ZM44-100C44-66 50-34 54-2H62C58-36 60-70 62-104Z"/></g>'

def city(x,y,k,c,lit,seed=3):
    """Nairobi from the park: KICC, Times Tower and their neighbours."""
    r=random.Random(seed); o=''
    B=[(-470,150,60),(-405,215,54),(-345,120,70),(-270,265,50),(-214,180,62),(-146,235,44),(-40,170,64),(110,300,56),(172,205,66),(244,140,58),(308,360,52),(366,230,60),(432,160,74),(512,250,48),(566,120,80)]
    def windows(x0,h,w):
        s=''
        for wy in range(16,int(h)-18,17):
            for wx in range(9,int(w)-10,13):
                if r.random()<.42: s+=f'<rect x="{x0+wx}" y="{-h+wy}" width="6" height="8" fill="{lit}" fill-opacity="{r.choice((.55,.8,.95))}"/>'
        return s
    for bx,h,w in B:
        o+=f'<rect x="{bx}" y="{-h}" width="{w}" height="{h+20}"/>'
        if h==300: o+=f'<path d="M{bx} {-h}l8-26h{w-16}l8 26z"/>'                       # Times Tower's crown
        if h==360: o+=f'<path d="M{bx} {-h}l{w/2}-46 {w/2} 46z"/><rect x="{bx+w/2-2}" y="{-h-86}" width="4" height="50"/>'
        if h in (265,250): o+=f'<rect x="{bx+w/2-2}" y="{-h-40}" width="4" height="42"/>'
        o+=windows(bx,h,w)
    # KICC: a round tower with ribs, its wide revolving top and the low amphitheatre
    o+='<path d="M38 14V-318H92V14Z"/><path d="M22-318H108L100-352H30Z"/><path d="M34-356H96L88-376H42Z"/><rect x="63" y="-430" width="4" height="56"/>'
    o+=''.join(f'<rect x="{44+i*11}" y="-306" width="4" height="310" fill="{lit}" fill-opacity=".28"/>' for i in range(4))+''.join(f'<rect x="{32+i*11}" y="-338" width="7" height="8" fill="{lit}" fill-opacity=".95"/>' for i in range(7))
    return f'<g transform="translate({x} {y}) scale({k})" fill="{c}">{o}</g>'

def ridge(points, color, total):
    """A soft line through (x, y) points, filled down to the bottom."""
    d = f'M{points[0][0]} {points[0][1]}'
    for (x0, y0), (x1, y1) in zip(points, points[1:]):
        m = (x1 - x0) * .45
        d += f'C{x0+m:.0f} {y0} {x1-m:.0f} {y1} {x1} {y1}'
    if isinstance(color, str): color = [color, color]
    key = 'r' + str(abs(hash((tuple(color), tuple(points)))))
    stops = ''.join(f'<stop offset="{i/(len(color)-1):.3f}" stop-color="{c}"/>' for i, c in enumerate(color))
    return (f'<linearGradient id="{key}" gradientUnits="userSpaceOnUse" x1="0" x2="{total}">{stops}</linearGradient>'
            f'<path fill="url(#{key})" d="{d}L{total} {H}L0 {H}Z"/>')

def scene(n, spec):
    total = n * W
    stops = lambda row: ''.join(f'<stop offset="{x/total:.4f}" stop-color="{c}"/>' for x, c in row)
    top, low = spec['sky']
    s = (f'<svg xmlns="http://www.w3.org/2000/svg" width="{total}" height="{H}" viewBox="0 0 {total} {H}"><defs>'
         f'<linearGradient id="t">{stops(top)}</linearGradient><linearGradient id="l">{stops(low)}</linearGradient>'
         '<linearGradient id="f" x2="0" y2="1"><stop offset=".22" stop-color="#fff" stop-opacity="0"/><stop offset=".8" stop-color="#fff"/></linearGradient>'
         f'<mask id="m"><rect width="{total}" height="{H}" fill="url(#f)"/></mask></defs>'
         f'<rect width="{total}" height="{H}" fill="url(#t)"/><rect width="{total}" height="{H}" fill="url(#l)" mask="url(#m)"/>')
    for x, y, r, inner, glow in spec['suns']:
        s += ''.join(f'<circle cx="{x}" cy="{y}" r="{r*k:.0f}" fill="{c}" fill-opacity="{o}"/>' for k, c, o in ((1.42, glow, .28), (1.2, glow, .42), (1, inner, 1)))
    s += ''.join(birds(*b) for b in spec.get('birds', []))
    # No star behind a word.
    s += ''.join(f'<circle cx="{x}" cy="{y}" r="{r}" fill="#FFF3D0" fill-opacity="{o}"/>' for x, y, r, o in spec.get('stars', [])
                 if not (90 < y < 480 and 60 < x % W < 960))
    for i, (color, points) in enumerate(spec['ridges'][:3]):
        s += spec.get('far', '') if i == 0 else spec.get('middle', '') if i == 2 else ''
        s += ridge(points, color, total)
    s += spec.get('near', '')
    s += ''.join(tree(*t) for t in spec['trees'])
    return s + '</svg>'

def front(n, spec):
    total = n * W
    return (f'<svg xmlns="http://www.w3.org/2000/svg" width="{total}" height="{H}" viewBox="0 0 {total} {H}">'
            + ''.join(ridge(points, color, total) for color, points in spec['ridges'][3:]) + '</svg>')

def line(n, ys, step=540):
    """Heights every half picture, repeated along the whole set."""
    return [(i * step, ys[i % len(ys)]) for i in range(n * W // step + 1)]

# ── A phone ───────────────────────────────────────────────────────────────
STATUS = ('<svg viewBox="0 0 1080 76" class="st"><g fill="#14241d" font-family="PJ" font-weight="700" font-size="35"><text x="62" y="55">TIME</text></g>'
          '<circle cx="540" cy="42" r="19" fill="#0a0d0c"/><g fill="#14241d"><path d="M868 54 896 26V54Z"/><path d="M816 34a34 34 0 0 1 40 0L836 56Z"/><rect x="914" y="28" width="52" height="27" rx="7"/><rect x="968" y="36" width="5" height="11" rx="2"/></g></svg>')

def phone(shot, x, y, w, tilt=0, time='10:05', cards=()):
    k = w / 1080
    return (f'<div class="ph" style="left:{x}px;top:{y}px;width:{w}px;height:{w*2400/1080:.0f}px;border-radius:{98*k:.0f}px;transform:rotate({tilt}deg)">'
            f'<div class="sc" style="border-radius:{98*k:.0f}px"><img src="{data(f"{RAW}/{shot}.png")}">{STATUS.replace("TIME", time)}</div>{"".join(card(shot, w, *c) for c in cards)}</div>')

def card(shot, width, box, scale=1.36, dx=0, tilt=0, radius=44, dy=0):
    """One card of the screen, larger and lifted off the phone it lies on."""
    image = Image.open(f'{RAW}/{shot}.png').convert('RGB').crop(box); b = io.BytesIO(); image.save(b, 'PNG')
    k = width / 1080 * scale; w, h = image.width * k, image.height * k
    x = (box[0] + box[2]) / 2 * width / 1080 - w / 2 + dx; y = (box[1] + box[3]) / 2 * width / 1080 - h / 2 + dy
    return (f'<img class="pop" src="data:image/png;base64,{base64.b64encode(b.getvalue()).decode()}" '
            f'style="left:{x:.0f}px;top:{y:.0f}px;width:{w:.0f}px;border-radius:{radius*k:.0f}px;transform:rotate({tilt}deg)">')

def icon(name, x, y, w, tilt=0): return art(f'mobile_patient/assets/tiles/{name}.webp', x, y, w, f'transform:rotate({tilt}deg)')

def art(path, x, y, w, extra=''): return f'<img class="art" src="{data(A+path)}" style="left:{x}px;top:{y}px;width:{w}px;{extra}">'

CSS = f'''@font-face{{font-family:PJ;src:url({FONT});font-weight:200 800}}
*{{margin:0;box-sizing:border-box}}body{{width:{W}px;height:{H}px;overflow:hidden;font-family:PJ;position:relative}}
.bg{{position:absolute;left:0;top:0}}
h1{{position:absolute;left:84px;top:104px;width:930px;font-size:106px;line-height:1.02;font-weight:800;letter-spacing:-3.4px;text-wrap:balance}}
p{{position:absolute;left:88px;width:860px;font-size:42px;line-height:1.3;font-weight:600;letter-spacing:-.3px;text-wrap:balance}}
.ph{{position:absolute;background:#0a0d0c;box-shadow:0 0 0 13px #0a0d0c,0 0 0 16px #3b4541,0 34px 70px 6px rgba(29,15,10,.42)}}
.sc{{position:absolute;inset:0;overflow:hidden}}.sc img{{width:100%;display:block}}.st{{position:absolute;left:0;top:0;width:100%}}
.pop{{position:absolute;box-shadow:0 26px 60px rgba(29,15,10,.38),0 0 0 2px rgba(255,255,255,.5)}}
.art{{position:absolute;filter:drop-shadow(0 18px 26px rgba(29,15,10,.28))}}'''

def page(back, fore, i, p):
    title = '<br>'.join(html.escape(t) for t in p['title'])
    top = 104 + len(p['title']) * 108 + 28
    at = f'style="left:{-i*W}px"'
    return (f'<style>{CSS}h1,p{{color:{p.get("ink", "#fff")}}}p{{top:{top}px}}</style><img class="bg" {at} src="{back}">'
            f'{"".join(p["body"])}<img class="bg" {at} src="{fore}"><h1>{title}</h1><p>{html.escape(p["sub"])}</p>')

r_ = random.Random(7)
GREENS = [[EDGE, EDGE], [HILL, HILL]]
SETS = {
    'patient': dict(
        sky=([(0, '#C63614'), (900, '#C93D15'), (1200, '#EE9C2A'), (1820, '#F3A52B'), (2215, '#C44319'), (3240, '#BC351B'), (4320, '#A62C22'), (5400, '#8A2436'), (6300, '#5C2052'), (7000, '#38265E'), (7700, '#241F54'), (8640, '#131A42')],
             [(0, '#FFC95A'), (1080, '#FFC451'), (1900, '#FFDC86'), (2700, '#FFB347'), (3800, '#F98A2B'), (5000, '#EC7040'), (6000, '#CF5A6A'), (6900, '#9A5C98'), (7700, '#64509C'), (8640, '#454A92')]),
        suns=[(880, 800, 290, '#FFE9A8', '#FFD98A'), (8505, 240, 62, '#FFF6DC', '#C9C2F2')],
        stars=[(r_.randint(6250, 8620), r_.randint(40, 1100), r_.choice((3, 3, 4, 5)), r_.choice((.5, .75, .95))) for _ in range(150)],
        birds=[(1130, 760, .9), (4900, 640, 1)],
        far=mount(2052, 1570, 1.1, '#B4532C', '#97391F', '#FFF3DC') + city(7396, 1600, 1.16, '#1B1236', '#FFD27A'),
        near=giraffe(2950, 1735, 2.05) + giraffe(2372, 1740, 1.5, -1),
        ridges=[(['#8A2616', '#A63A1A', '#A63A1A', '#8A2616', '#7A2430', '#4E1F46', '#2A1C4A'], line(8, [1500, 1440, 1500, 1540, 1460])),
                (['#D9822B', '#E09A35', '#D07A28', '#C05F24', '#94423A', '#573058', '#33265A'], line(8, [1600, 1650, 1580, 1610, 1640, 1570])),
                (['#C0651F', '#C77322', '#B0561E', '#94401F', '#6E2C38', '#40244E', '#282150'], line(8, [1740, 1690, 1730, 1680])),
                ([EDGE, EDGE, EDGE, '#0E5C46', '#0C4545'], line(8, [1792, 1822, 1776, 1812, 1838, 1790])),
                ([HILL, HILL, HILL, '#0A4438', '#08333A'], line(8, [1836, 1856, 1822, 1850, 1868, 1830]))],
        trees=[(1085, 1610, 3.3), (4330, 1610, 2.7), (5400, 1610, 3.0), (6300, 1600, 2.2)],
        pictures=[
            dict(title=['Healthcare', 'in your hands'], sub='HIV prevention, peer support and doctors, for young adults',
                 body=[phone('patient-01-home', 424, 500, 590), icon('prevention', 56, 590, 232, -9), icon('support_chat', 214, 838, 176, 9), icon('book', 40, 1010, 168, -6),
                       art('mobile_patient/assets/onboarding/guide_palm.webp', -128, 1240, 800)]),
            dict(title=['Learn about HIV', 'and sexual health'], sub='Short guides, videos and quizzes, in plain words', ink=INK,
                 body=[phone('patient-02-education', 220, 520, 640, -4, cards=[((52, 888, 1028, 1160), 1.36, -20, 1, 60)]), icon('videos', 40, 1420, 230, -8)]),
            dict(title=['Ask without', 'your name'], sub='Anonymous questions, answered by verified doctors',
                 body=[phone('patient-03-support-chat', 200, 520, 640, 4, cards=[((54, 1682, 1026, 1816), 1.4, 10, -1, 67)]), icon('support_chat', 26, 560, 236, -9)]),
            dict(title=['Someone', 'on your side'], sub='Book a chat or call with a trained peer navigator',
                 body=[phone('patient-11-peers', 66, 500, 610), art('mobile_patient/assets/illustrations/peer_navigator_hero.webp', 440, 1080, 690, 'transform:scaleX(-1)')]),
            dict(title=['See a doctor', 'by video or chat'], sub='Pick a time that suits you, with a verified doctor',
                 body=[phone('patient-09-booking', 424, 500, 590, cards=[((6, 1064, 1074, 1446), 1.16, -44, 0, 50, 10)]), icon('book', 60, 600, 262, -8),
                       art('mobile_patient/assets/illustrations/doctor_consult_hero.webp', -90, 1190, 610)]),
            dict(title=['Message your', 'doctor in private'], sub='Type a question and get the answer in your chat',
                 body=[phone('patient-10-chat', 220, 520, 640, -4, time='9:14', cards=[((42, 1229, 927, 1453), 1.42, 6, 1, 46)]), icon('bookchat', 816, 566, 220, 9)]),
            dict(title=['Find a clinic', 'you can trust'], sub='Testing, PrEP and treatment, with hours and directions',
                 body=[phone('patient-07-facilities', 200, 520, 640, 4, cards=[((26, 806, 1054, 1250), 1.2, 0, -1, 50, 15)])]),
            dict(title=['Never miss', 'what matters'], sub='Reminders for medicine, tests and appointments',
                 body=[phone('patient-06-reminders', 424, 500, 590, time='12:02'), icon('reminders', 70, 590, 270, -10), icon('records', 226, 880, 170, 8),
                       art('mobile_patient/assets/onboarding/guide_thumb.webp', -120, 1180, 690)]),
        ]),
    'care': dict(
        sky=([(0, '#0A5C40'), (1080, '#0A6047'), (2160, '#0B6559'), (3240, '#0D5F6B'), (4320, '#125675'), (5000, '#1F4778'), (5700, '#4B2E6E'), (6480, '#852852'), (7400, '#B22E22'), (8640, '#C43F18')],
             [(0, '#FFD27A'), (1080, '#E9D98A'), (2160, '#9FD8C0'), (3240, '#8FD0CE'), (4320, '#A9D3DC'), (5300, '#BDB4E2'), (6300, '#F2A08C'), (7300, '#FFB95A'), (8640, '#FFDC86')]),
        suns=[(880, 800, 280, '#FFE9A8', '#FFDF9A'), (7560, 860, 250, '#FFE9A8', '#FFD98A')],
        birds=[(1970, 640, .9), (5210, 660, .9)],
        ridges=[(['#1E7A55', '#2B8463', '#2A7F78', '#2B7488', '#5A4C86', '#93394C', '#8A2616'], line(8, [1500, 1420, 1480, 1540, 1440])),
                (['#E3A03A', '#8DAF55', '#4F9C7C', '#4C94A0', '#8A6AA0', '#D9785A', '#D9822B'], line(8, [1600, 1650, 1570, 1610, 1640, 1560])),
                (['#C77322', '#5C8A3E', '#2F7D60', '#2D7280', '#6A4A86', '#B4543A', '#C0651F'], line(8, [1740, 1690, 1730, 1680])),
                (EDGE, line(8, [1792, 1822, 1776, 1812, 1838, 1790])), (HILL, line(8, [1836, 1856, 1822, 1850, 1868, 1830]))],
        trees=[(1085, 1610, 3.1), (3250, 1590, 2.4), (5400, 1610, 3.1), (7560, 1600, 2.5)],
        pictures=[
            dict(file='1-doctor-01-home', title=['Your clinic day', 'at a glance'], sub='Today\'s visits, open questions and your availability',
                 body=[phone('doctor-01-home', 424, 500, 590), art('mobile/assets/onboarding/doctor.webp', -60, 1130, 640)]),
            dict(file='2-doctor-02-appointments', title=['Video and chat', 'consultations'], sub='See who is next and join on time',
                 body=[phone('doctor-02-appointments', 220, 500, 640, cards=[((46, 404, 1034, 706), 1.4, -30, -3, 56)])]),
            dict(file='3-doctor-03-patient-details', title=['Know the patient', 'before you start'], sub='Reason for the visit, history and files',
                 body=[phone('doctor-03-patient-details', 220, 500, 640, cards=[((50, 1255, 1030, 1434), 1.4, 30, 3, 48)])]),
            dict(file='4-doctor-04-availability', title=['You set', 'the hours'], sub='Open 10-minute slots; patients book only those',
                 body=[phone('doctor-04-availability', 220, 500, 640, cards=[((40, 880, 1040, 1080), 1.38, -24, -3, 40)])]),
            dict(file='5-doctor-05-qna', title=['Answer open', 'questions'], sub='Patients ask anonymously; everyone can read the answer',
                 body=[phone('doctor-05-qna', 220, 500, 640, cards=[((46, 460, 1034, 720), 1.4, 24, 3, 56)])]),
            dict(file='6-peer-01-home', title=['For peer', 'navigators too'], sub='Requests, sessions and chats on one screen',
                 body=[phone('peer-01-home', 424, 500, 590), art('mobile/assets/onboarding/peer.webp', -60, 1130, 640)]),
            dict(file='7-peer-03-schedule', title=['Support slots', 'in a few taps'], sub='Choose the day, the hours and the length',
                 body=[phone('peer-03-schedule', 220, 500, 640, cards=[((45, 1606, 1035, 1787), 1.4, -24, -3, 46)])]),
            dict(file='8-peer-04-chat', title=['Stay in touch', 'between visits'], sub='Chat or call with the people you support',
                 body=[phone('peer-04-chat', 220, 500, 640, cards=[((251, 1355, 1047, 1703), 1.36, 24, 3, 44)])]),
        ]),
}

FEATURES = {
    'patient': dict(title='AfyaMkononi', line='Healthcare in your hands', sky='patient', sun=(664, 208, 186),
                    art=[('mobile_patient/assets/onboarding/guide_palm.webp', -22, 26, 566, '')]),
    'care': dict(title='AfyaMkononi Care', line='For doctors and peer navigators', sky='care', sun=(512, 208, 186),
                 art=[('mobile/assets/onboarding/doctor.webp', 6, 112, 356, ''), ('mobile/assets/onboarding/peer.webp', 670, 112, 338, 'transform:scaleX(-1)')]),
}

def feature(spec):
    """1024 x 500: the sun of the same landscape rises with the logo in it."""
    top, low, far, mid, near = (('#CB3A16', '#FFC95A', '#8A2616', '#D9822B', '#C0651F') if spec['sky'] == 'patient'
                                else ('#0A5C40', '#FFD98A', '#1E7A55', '#E3A03A', '#C77322'))
    x, y, r = spec['sun']
    hill = lambda c, pts: f'<path fill="{c}" d="M0 500L0 {pts[0]}C170 {pts[1]} 340 {pts[2]} 512 {pts[3]}S860 {pts[4]} 1024 {pts[5]}L1024 500Z"/>'
    glow = ''.join(f'<circle cx="{x}" cy="{y}" r="{r*k:.0f}" fill="#FFE2A0" fill-opacity="{o}"/>' for k, o in ((1.42, .3), (1.2, .45)))
    back = (f'<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="500"><defs><linearGradient id="g" x2="0" y2="1"><stop stop-color="{top}"/><stop offset=".9" stop-color="{low}"/></linearGradient></defs>'
            f'<rect width="1024" height="500" fill="url(#g)"/>{glow}<circle cx="{x}" cy="{y}" r="{r}" fill="#FFF6DC"/>'
            + (mount(388, 372, .4, '#A9472A', '#8A3420', '#FFF3DC') if spec['sky'] == 'patient' else '') + hill(far, (352, 330, 372, 350, 330, 356)) + hill(mid, (384, 372, 398, 388, 366, 378)) + ('' if spec['sky'] == 'patient' else tree(432, 404, .4))
            + ('' if spec['sky'] == 'patient' else tree(600, 402, .32)) + hill(near, (412, 398, 420, 408, 392, 404)) + (giraffe(936, 412, .74, -1) if spec['sky'] == 'patient' else '') + '</svg>')
    fore = f'<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="500">{hill(EDGE, (414, 400, 424, 412, 398, 410))}{hill(HILL, (426, 412, 434, 422, 410, 420))}</svg>'
    svg = lambda s: 'data:image/svg+xml;base64,' + base64.b64encode(s.encode()).decode()
    pics = ''.join(f'<img class="art" src="{data(A+a)}" style="left:{ax}px;top:{ay}px;width:{aw}px;{e}">' for a, ax, ay, aw, e in spec['art'])
    size = 46 if len(spec['title']) < 12 else 37
    return (f'<style>{CSS}body{{width:1024px;height:500px}}.b{{position:absolute;left:{x-190}px;width:380px;text-align:center}}'
            f'.n{{top:{y+46}px;font-size:{size}px;font-weight:800;letter-spacing:-1.3px;color:#0B4F34}}.l{{top:436px;left:{x-300}px;width:600px;font-size:30px;font-weight:700;color:#FFFBF2;letter-spacing:-.3px}}</style>'
            f'<img class="bg" src="{svg(back)}"><img class="b" style="left:{x-104}px;top:{y-160}px;width:208px" src="{data(A+"mobile_patient/assets/brand/afya_logo.webp")}">'
            f'<div class="b n">{spec["title"]}</div>{pics}<img class="bg" src="{svg(fore)}"><div class="b l">{spec["line"]}</div>')

def light(c):
    c = [v / 255 / 12.92 if v <= 10 else ((v / 255 + .055) / 1.055) ** 2.4 for v in c[:3]]
    return .2126 * c[0] + .7152 * c[1] + .0722 * c[2]

def contrast(shot, box, ink):
    """The weakest contrast between [ink] and what lies behind it (the worst 2 percent left out)."""
    px = sorted(light(c) for c in shot.crop(box).resize((60, 20)).get_flattened_data()); a = light(ink)
    return min((max(a, v) + .05) / (min(a, v) + .05) for v in (px[24], px[-24]))

os.makedirs(OUT, exist_ok=True)
svg = lambda s: 'data:image/svg+xml;base64,' + base64.b64encode(s.encode()).decode()
with sync_playwright() as p:
    b = p.chromium.launch(executable_path=os.environ.get('BROWSER'))
    tab = b.new_page(viewport={'width': W, 'height': H})
    for name, spec in SETS.items():
        if ONLY and name not in ONLY: continue
        n = len(spec['pictures']); back, fore = svg(scene(n, spec)), svg(front(n, spec))
        for i, picture in enumerate(spec['pictures']):
            tab.set_content(page(back, fore, i, picture)); tab.evaluate('document.fonts.ready'); tab.wait_for_timeout(150)
            tab.screenshot(path=f"{OUT}/{name}-phone-{picture.get('file', i+1)}.png")
            boxes = tab.evaluate("""() => ['h1', 'p'].map(q => { const r = document.createRange(); r.selectNodeContents(document.querySelector(q));
                const b = r.getBoundingClientRect(); return [b.left, b.top, b.right, b.bottom].map(Math.round); })""")
            tab.add_style_tag(content='h1,p{visibility:hidden}')
            shot = Image.open(io.BytesIO(tab.screenshot())).convert('RGB')
            ink = (29, 15, 10) if picture.get('ink') else (255, 255, 255)
            print(name, i + 1, 'headline %.1f  line %.1f' % tuple(contrast(shot, b, ink) for b in boxes), boxes, flush=True)
        tab.set_viewport_size({'width': 1024, 'height': 500}); tab.set_content(feature(FEATURES[name])); tab.wait_for_timeout(200)
        tab.screenshot(path=f'{OUT}/{name}-feature-1024x500.png'); tab.set_viewport_size({'width': W, 'height': H})
    b.close()
