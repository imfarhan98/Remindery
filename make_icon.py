import glob
import os
import re

from PIL import Image, ImageDraw

MAIN = 'app/android/app/src/main'
INDIGO = (79, 70, 229, 255)
WHITE = (255, 255, 255, 255)
AMBER = (245, 158, 11, 255)
SS = 4  # supersampling factor, makes the edges smooth


def bezier(p0, p1, p2, p3, n=24):
    pts = []
    for i in range(n + 1):
        t = i / n
        a = (1 - t) ** 3
        b = 3 * (1 - t) ** 2 * t
        c = 3 * (1 - t) * t ** 2
        d = t ** 3
        pts.append((a * p0[0] + b * p1[0] + c * p2[0] + d * p3[0],
                    a * p0[1] + b * p1[1] + c * p2[1] + d * p3[1]))
    return pts


# Bell outline on a 96x96 grid
BELL = (bezier((48, 22), (34, 22), (26, 32), (26, 46))
        + [(26, 60), (20, 68), (76, 68), (70, 60), (70, 46)]
        + bezier((70, 46), (70, 32), (62, 22), (48, 22)))


def bt(x, y):
    # bell is drawn at 0.8 scale around the centre of the note
    return (48 + (x - 48) * 0.8, 48 + (y - 50) * 0.8)


def draw_symbol(d, tx, ty, k):
    """Note card + indigo bell + amber dot. (tx, ty) = offset, k = pixels per grid unit."""
    def P(x, y):
        return (tx + x * k, ty + y * k)

    def circle(cx, cy, r, fill):
        x, y = P(cx, cy)
        d.ellipse([x - r * k, y - r * k, x + r * k, y + r * k], fill=fill)

    d.rounded_rectangle([*P(16, 12), *P(80, 84)], radius=10 * k, fill=WHITE)
    d.polygon([P(*bt(x, y)) for x, y in BELL], fill=INDIGO)
    kx, ky = bt(48, 18)
    circle(kx, ky, 3.5 * 0.8, INDIGO)
    cx, cy = bt(48, 76)
    circle(cx, cy, 6 * 0.8, INDIGO)
    circle(66, 28, 7, AMBER)


def legacy(size, rounded=True):
    big = size * SS
    im = Image.new('RGBA', (big, big), (0, 0, 0, 0))
    d = ImageDraw.Draw(im)
    k = big / 96
    if rounded:
        d.rounded_rectangle([0, 0, big - 1, big - 1], radius=22 * k, fill=INDIGO)
    else:
        d.rectangle([0, 0, big, big], fill=INDIGO)
    draw_symbol(d, 0, 0, k)
    return im.resize((size, size), Image.LANCZOS)


def foreground(size):
    # adaptive icon: 108dp canvas, keep the symbol inside the 66dp safe zone
    big = size * SS
    im = Image.new('RGBA', (big, big), (0, 0, 0, 0))
    d = ImageDraw.Draw(im)
    k = big / 108 * (60 / 72)
    off = big / 2 - 48 * k
    draw_symbol(d, off, off, k)
    return im.resize((size, size), Image.LANCZOS)


# ---------------------------------------------------------------- PNG icons
dens = {'mdpi': 1, 'hdpi': 1.5, 'xhdpi': 2, 'xxhdpi': 3, 'xxxhdpi': 4}
for name, s in dens.items():
    folder = '%s/res/mipmap-%s' % (MAIN, name)
    os.makedirs(folder, exist_ok=True)
    legacy(int(48 * s)).save(folder + '/ic_launcher.png')
    foreground(int(108 * s)).save(folder + '/ic_launcher_foreground.png')

legacy(512, rounded=False).save('playstore_icon_512.png')

os.makedirs(MAIN + '/res/mipmap-anydpi-v26', exist_ok=True)
open(MAIN + '/res/mipmap-anydpi-v26/ic_launcher.xml', 'w').write('''<?xml version="1.0" encoding="utf-8"?>
<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">
    <background android:drawable="@color/ic_launcher_background"/>
    <foreground android:drawable="@mipmap/ic_launcher_foreground"/>
</adaptive-icon>
''')

os.makedirs(MAIN + '/res/values', exist_ok=True)
open(MAIN + '/res/values/ic_colors.xml', 'w').write('''<?xml version="1.0" encoding="utf-8"?>
<resources>
    <color name="ic_launcher_background">#4F46E5</color>
</resources>
''')

# ------------------------------------------ white bell for notification bar
os.makedirs(MAIN + '/res/drawable', exist_ok=True)
open(MAIN + '/res/drawable/ic_stat_bell.xml', 'w').write('''<?xml version="1.0" encoding="utf-8"?>
<vector xmlns:android="http://schemas.android.com/apk/res/android"
    android:width="24dp"
    android:height="24dp"
    android:viewportWidth="96"
    android:viewportHeight="96">
    <path
        android:fillColor="#FFFFFF"
        android:pathData="M48,22 c-14,0 -22,10 -22,24 v14 l-6,8 h56 l-6,-8 V46 c0,-14 -8,-24 -22,-24z"/>
    <path
        android:fillColor="#FFFFFF"
        android:pathData="M42,76 a6,6 0 1,0 12,0 a6,6 0 1,0 -12,0z"/>
</vector>
''')

for kt in glob.glob(MAIN + '/kotlin/**/AlarmService.kt', recursive=True):
    t = open(kt).read().replace('R.mipmap.ic_launcher', 'R.drawable.ic_stat_bell')
    open(kt, 'w').write(t)

# ------------------------------------------------------------- app name
m = MAIN + '/AndroidManifest.xml'
s = re.sub(r'android:label="[^"]*"', 'android:label="NudgeNote"', open(m).read())
open(m, 'w').write(s)

print('icons + app name done')