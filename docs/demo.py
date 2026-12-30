# Draws docs/demo.mp4: the pointer going from the PC to the Mac and back. Same motion as core/motion.blood.
import math, subprocess, sys
from PIL import Image, ImageDraw
W, H, S, FPS = 1080, 1080, 2, 60
PC, MAC = (90, 80, 990, 590), (260, 650, 820, 1010)   # screens: left, top, right, bottom
RED, INK, BG = (200, 16, 46), (24, 26, 32), (12, 13, 16)

class Swell:
    k = v = hold = push = 0.0
    def step(s, dt):
        s.hold -= dt; e = s.push * s.push * (3 - 2 * s.push)
        to = 1.0 if s.hold > 0 else e * .9; w = 24 if to > s.k else 11
        d = s.k - to; q = (s.v + w * d) * dt; x = math.exp(-w * dt)
        s.k, s.v = to + (d + q) * x, (s.v - w * q) * x

def ease(t): t = max(0, min(1, t)); return t * t * (3 - 2 * t)
def swell(img, k, cx, y, up, clip):
    if k < .01: return
    a = ease(k * 1.6) * .85; w = 88 - 14 * k; h = 54 * k
    pts = [(cx + d, y - up * h * math.exp(-d * d / (w * w))) for d in range(-240, 241, 3)]
    layer = Image.new('RGBA', img.size, (0, 0, 0, 0))
    ImageDraw.Draw(layer).polygon([(p[0] * S, p[1] * S) for p in pts] + [((cx + 240) * S, y * S), ((cx - 240) * S, y * S)], fill=RED + (int(a * 255),))
    img.alpha_composite(layer)
def pointer(d, x, y):
    p = [(0, 0), (0, 29), (7, 23), (12, 34), (17, 32), (12, 21), (21, 21)]
    d.polygon([((x + a) * S, (y + b) * S) for a, b in p], fill='white', outline=(0, 0, 0), width=2 * S)
def screen(d, r, stand):
    x0, y0, x1, y1 = [v * S for v in r]
    d.rounded_rectangle((x0 - 10 * S, y0 - 10 * S, x1 + 10 * S, y1 + 10 * S), 18 * S, fill=(44, 47, 56)); d.rectangle((x0, y0, x1, y1), fill=INK)

base = Image.new('RGBA', (W * S, H * S), BG + (255,)); d = ImageDraw.Draw(base)
screen(d, PC, True); screen(d, MAC, False)
ff = subprocess.Popen(['ffmpeg', '-y', '-loglevel', 'error', '-f', 'rawvideo', '-pix_fmt', 'rgb24', '-s', f'{W}x{H}', '-r', str(FPS), '-i', '-', '-c:v', 'libx264', '-crf', '16', '-pix_fmt', 'yuv420p', sys.argv[1]], stdin=subprocess.PIPE)
pc, mac = Swell(), Swell(); X = 540
# time, place: on the PC down to its edge, push, out of the Mac's top, a small loop, back up
for f in range(int(5.4 * FPS)):
    t = f / FPS; pc.push = mac.push = 0; on_mac = False; x = X
    if t < 1.1: y = 230 + (588 - 230) * ease(t / 1.1); x = 400 + (X - 400) * ease(t / 1.1)
    elif t < 1.6: y = 588; pc.push = (t - 1.1) / .5
    elif t < 4.0:
        on_mac = True; u = t - 1.6
        y = 654 + 190 * ease(u / .8) * (1 - ease((u - 1.5) / .5)); x = X + 90 * math.sin(math.pi * max(0, min(1, (u - .3) / 1.6)))
        if u > 2.0: mac.push = min(1, (u - 2.0) / .4)
    else: y = 584 - (584 - 230) * ease((t - 4.0) / 1.2); x = X + (400 - X) * ease((t - 4.0) / 1.2)
    for at, a, b in ((1.6, pc, mac), (4.0, mac, pc)):
        if abs(t - at) < .5 / FPS: a.hold, b.hold = .07, .12
    pc.step(1 / FPS); mac.step(1 / FPS)
    img = base.copy(); swell(img, pc.k, X, PC[3], 1, PC); swell(img, mac.k, X, MAC[1], -1, MAC)
    pointer(ImageDraw.Draw(img), x, min(y, (MAC if on_mac else PC)[3] - 2))
    ff.stdin.write(img.convert('RGB').resize((W, H), Image.LANCZOS).tobytes())
ff.stdin.close(); ff.wait()
