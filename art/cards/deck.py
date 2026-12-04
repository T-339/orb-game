"""Spamly Wars card deck builder.

One Gemini master per court figure (top half only, straight from the full card).
Everything suit-specific is done here: pips from the game's own icons, suit colour,
rank-letter colour, glow. Aces are built entirely in code.

Usage:  python3 deck.py            -> builds every suit into out/ (about 30 seconds)
        python3 deck.py sword      -> builds one suit
Needs Pillow and numpy (pip install pillow numpy).
"""
import colorsys, os
from PIL import Image, ImageDraw, ImageFilter, ImageFont

HERE = os.path.dirname(os.path.abspath(__file__))
SPRITES = os.path.join(HERE, '..', '..', 'web', 'sprites') + '/'   # fallback only: every suit has a hires/ icon
OUT = os.path.join(HERE, 'out')
FONT = os.path.join(HERE, 'fonts', 'Bitter[wght].ttf')   # SIL Open Font Licence, see fonts/OFL.txt

CREAM = (249, 234, 206)
PLUM_BG = (92, 40, 82)
FRAME_PLUM = (110, 52, 74)

# Positions in master-half coordinates (664 x 510), measured on the King master.
INDEX = (24, 40, 96, 136)      # rank letter
CORNER = (22, 138, 97, 220)    # small corner pip
BIG = (110, 88, 234, 236)      # big pip beside the head

# hue: new hue for the hot-pink parts (None = keep pink)
# sat/val: multipliers so yellows stay bright and greens stay rich
# ink: rank letter colour.  bright: glow / accent colour
SUITS = {
    'heart':     dict(icon='icon_heart.png', neon=True, hue=None,  sat=1.0,  val=1.0,  ink=(170, 25, 110), bright=(255, 90, 200), deep=(235, 30, 140), pipscale=1.15),
    'clover':    dict(icon='icon_clover.png',    hue=0.36,  sat=0.8,  val=0.78, ink=(25, 110, 50),  bright=(90, 230, 120)),
    'cherry':    dict(upright=True, icon='icon_cherry.png',    hue=0.985, sat=1.0,  val=0.82, ink=(150, 10, 35),  bright=(255, 60, 90)),
    'seven':     dict(upright=True, icon='icon_seven.png',     hue=0.0,   sat=1.0,  val=0.95, ink=(185, 20, 20),  bright=(255, 70, 50)),
    'grapes':    dict(upright=True, icon='icon_grapes.png',    hue=0.78,  sat=0.85, val=0.82, ink=(95, 35, 140),  bright=(190, 110, 255)),
    'lemon':     dict(icon='icon_lemon.png',     hue=0.15,  sat=0.9,  val=1.0,  ink=(140, 110, 10), bright=(255, 235, 80)),
    'orange':    dict(icon='icon_orange.png',    hue=0.07,  sat=1.0,  val=1.0,  ink=(200, 90, 10),  bright=(255, 160, 50)),
    'melon':     dict(icon='icon_melon.png',     hue=0.0,   sat=0.75, val=1.0,  ink=(30, 120, 60),  bright=(255, 110, 110)),
    'coin':      dict(icon='icon_coin.png',      hue=0.13,  sat=0.9,  val=0.95, ink=(165, 120, 10), bright=(255, 210, 60)),
    'crown':     dict(upright=True, icon='icon_crown.png',     hue=0.97,  sat=0.9,  val=0.78, ink=(130, 20, 50),  bright=(255, 80, 120)),
    'diamond':   dict(icon='icon_diamond.png',   hue=0.52,  sat=0.6,  val=1.0,  ink=(30, 120, 160), bright=(130, 230, 255)),
    'bar':       dict(upright=True, icon='icon_bar.png',       hue=0.10,  sat=0.85, val=0.9,  ink=(140, 95, 20),  bright=(255, 190, 70)),
    'bluebar':   dict(upright=True, icon='icon_barblue.png', neon=True, hue=0.58,  sat=1.0,  val=1.0,  ink=(20, 80, 200),  bright=(60, 170, 255), deep=(20, 110, 230)),
    'bell':      dict(upright=True, icon='icon_bell.png',      hue=0.06,  sat=0.75, val=0.85, ink=(150, 75, 30),  bright=(240, 150, 80)),
    'horseshoe': dict(upright=True, icon='icon_horseshoe.png', hue=0.08,  sat=0.45, val=0.8,  ink=(105, 80, 55),  bright=(210, 170, 120)),
    'shield':    dict(upright=True, icon='icon_shield.png',    hue=0.60,  sat=0.45, val=0.85, ink=(60, 80, 120),  bright=(150, 190, 240)),
    'sword': dict(upright=True, pipscale=1.3, icon='icon_sword.png', hue=0.62, sat=0.12, val=0.78, ink=(70,76,92), bright=(205,215,232)),
    'star':      dict(icon='icon_star.png',      hue=0.12,  sat=1.0,  val=1.0,  ink=(175, 120, 0),  bright=(255, 215, 70)),
}

COURT = {  # rank letter -> master half image
    'K': os.path.join(HERE, 'king_master_half_full.png'),
    'Q': os.path.join(HERE, 'queen_master_half_full.png'),
    'J': os.path.join(HERE, 'jack_master_half_full.png'),   # stray staff painted out (jack_full_fixed.png)
}


# ---------- helpers ----------
def is_pinkish(r, g, b, min_s=0.07):
    h, s, v = colorsys.rgb_to_hsv(r / 255, g / 255, b / 255)
    return s > min_s and (h > 0.84 or h < 0.03)


HIRES = os.path.join(HERE, 'hires')   # originals cut from the Gemini sheets (extract_icons.py)


def load_icon(name, neon=False, deep=None):
    """Suit icon. Uses the full-size original from hires/ when there is one, else the game's
    128 px sprite with its dark halo removed (the icons were made for dark backgrounds).
    neon=True: a glowing-tube icon; keep only the lit tube, then thicken it a touch."""
    hp = os.path.join(HIRES, name)
    if os.path.exists(hp):
        return load_hires(hp, neon, deep)
    ic = Image.open(SPRITES + name).convert('RGBA')
    px = ic.load()
    for y in range(ic.height):
        for x in range(ic.width):
            r, g, b, a = px[x, y]
            if a == 0:
                continue
            v = max(r, g, b) / 255
            if neon:
                k = min(1.0, max(0.0, (v - 0.40) / 0.25))
            elif a < 235 and v < 0.55:               # soft dark fringe
                k = min(1.0, max(0.0, (v - 0.25) / 0.30))
            else:
                k = 1.0
            if a < 60:
                k = 0.0                               # faint outer haze
            px[x, y] = (r, g, b, int(a * k))
    if not neon:
        # peel the dark brown "scorched" halo inward from the outside, a pixel at a time;
        # only dark brown/grey pixels touching transparency go, so stems and dark reds survive
        px = ic.load()
        W, H = ic.size
        def removable(r, g, b):
            h, s_, v = colorsys.rgb_to_hsv(r / 255, g / 255, b / 255)
            return v < 0.42 and (s_ < 0.25 or 0.03 < h < 0.15)
        for _ in range(6):
            kill = []
            for y in range(H):
                for x in range(W):
                    r, g, b, a = px[x, y]
                    if a == 0 or not removable(r, g, b):
                        continue
                    for dx, dy in ((1, 0), (-1, 0), (0, 1), (0, -1)):
                        nx, ny = x + dx, y + dy
                        if not (0 <= nx < W and 0 <= ny < H) or px[nx, ny][3] < 40:
                            kill.append((x, y)); break
            if not kill:
                break
            for x, y in kill:
                r, g, b, a = px[x, y]
                px[x, y] = (r, g, b, 0)
    if neon:
        # bold coloured tube underneath the lit core so it reads on a cream card
        a = ic.split()[3].point(lambda v: 255 if v > 90 else 0).filter(ImageFilter.MaxFilter(7)).filter(ImageFilter.GaussianBlur(1))
        base = Image.new('RGBA', ic.size, (deep or (220, 30, 140)) + (0,))
        base.putalpha(a)
        base.alpha_composite(ic)
        ic = base
    return ic.crop(ic.getbbox())


def load_hires(path, neon=False, deep=None):
    ic = Image.open(path).convert('RGBA')
    if neon:
        import numpy as np
        arr = np.asarray(ic).astype(np.float32) / 255
        v = (arr[..., :3] * arr[..., 3:]).max(axis=2)          # brightness as seen on black
        arr[..., 3] *= np.clip((v - 0.40) / 0.25, 0, 1)         # keep only the lit tube
        ic = Image.fromarray((arr * 255).astype(np.uint8), 'RGBA')
        r = max(1, round(max(ic.size) * 3 / 128))               # same thickening as the 128 px version
        a = ic.split()[3].point(lambda x: 255 if x > 90 else 0)
        a = a.filter(ImageFilter.MaxFilter(2 * r + 1)).filter(ImageFilter.GaussianBlur(r / 3))
        base = Image.new('RGBA', ic.size, (deep or (220, 30, 140)) + (0,))
        base.putalpha(a)
        base.alpha_composite(ic)
        ic = base
    return ic.crop(ic.getbbox())


def tinted(mask, colour, strength=1.0):
    """Solid colour layer using mask as alpha (no dark fringe when blurred)."""
    layer = Image.new('RGBA', mask.size, colour + (0,))
    layer.putalpha(mask.point(lambda v: int(v * strength)))
    return layer


def stamp(img, icon, box, bright, scale=1.0, angle=0):
    x0, y0, x1, y1 = box
    s = int(min(x1 - x0, y1 - y0) * scale)
    ic = icon.copy()
    k = s / max(ic.size)
    ic = ic.resize((max(1, int(ic.width * k)), max(1, int(ic.height * k))), Image.LANCZOS)
    if k > 1.2:
        # enlarged icons: rebuild a smooth edge instead of blown-up pixel steps
        a = ic.split()[3].filter(ImageFilter.GaussianBlur(k * 0.5))
        ic.putalpha(a.point(lambda v: 0 if v < 100 else 255 if v > 160 else int((v - 100) * 255 / 60)))
    if angle:
        ic = ic.rotate(angle, expand=True, resample=Image.BICUBIC)
    cx, cy = (x0 + x1) // 2, (y0 + y1) // 2
    pos = (cx - ic.width // 2, cy - ic.height // 2)
    # soft neon glow in the suit colour behind the pip
    a = ic.split()[3].filter(ImageFilter.GaussianBlur(max(3, s // 14)))
    glow = Image.new('RGBA', ic.size, bright + (0,))
    glow.putalpha(a.point(lambda v: int(v * 0.30)))
    if img.mode == 'RGBA':
        img.alpha_composite(glow, (max(0, pos[0]), max(0, pos[1])))
        img.alpha_composite(ic, (max(0, pos[0]), max(0, pos[1])))
    else:
        img.paste(glow, pos, glow)
        img.paste(ic, pos, ic)


def recolour(img, cfg):
    if cfg['hue'] is None:
        return
    px = img.load()
    for y in range(img.height):
        for x in range(img.width):
            r, g, b = px[x, y]
            h, s, v = colorsys.rgb_to_hsv(r / 255, g / 255, b / 255)
            # hot pinks / magentas only; the dark plum robes stay plum (theme colour)
            if s > 0.22 and v > 0.6 and (h > 0.86 or h < 0.03):
                nr, ng, nb = colorsys.hsv_to_rgb(cfg['hue'], min(1, s * cfg['sat']), min(1, v * cfg['val']))
                px[x, y] = (int(nr * 255), int(ng * 255), int(nb * 255))


def ink_letter(img, box, ink):
    px = img.load()
    x0, y0, x1, y1 = box
    for y in range(y0, y1):
        for x in range(x0, x1):
            r, g, b = px[x, y]
            L = (r + g + b) / 765
            if L < 0.78:
                t = L / 0.78
                px[x, y] = tuple(int(c * (1 - t) + o * t) for c, o in zip(ink, (r, g, b)))


def erase_pips(img):
    px = img.load()
    for box in (CORNER, BIG):
        x0, y0, x1, y1 = box
        # match the local card cream so no patch edge shows
        ring = [px[x, y] for x in range(x0 - 6, x1 + 6) for y in (y0 - 4, y1 + 3)
                if min(px[x, y]) > 175 and not is_pinkish(*px[x, y], 0.05)]
        local = tuple(sorted(c[i] for c in ring)[len(ring) // 2] for i in range(3)) if ring else CREAM
        for y in range(y0, y1):
            for x in range(x0, x1):
                r, g, b = px[x, y]
                if min(r, g, b) > 175 or is_pinkish(r, g, b, 0.05):
                    px[x, y] = local


def assemble(top):
    """Top half -> full card (point-symmetric), RGBA with rounded corners."""
    w, h = top.size
    face = Image.new('RGBA', (w, 2 * h))
    face.paste(top, (0, 0))
    face.paste(top.rotate(180), (0, h))
    mask = Image.new('L', face.size, 0)
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, w - 1, 2 * h - 1), 30, fill=255)
    face.putalpha(mask)
    return face


def present(card, cfg, pad=70):
    """Card on the plum background with the neon glow, for previews and the lobby."""
    W, H = card.width + 2 * pad, card.height + 2 * pad
    bg = Image.new('RGB', (W, H), PLUM_BG)
    glow = Image.new('RGBA', (W, H), (0, 0, 0, 0))
    g = ImageDraw.Draw(glow)
    second = (80, 225, 255) if cfg['hue'] is None or not (0.45 < cfg['hue'] < 0.7) else (255, 90, 200)
    g.rounded_rectangle((pad - 4, pad - 4, pad + card.width + 4, pad + card.height // 2), 40, outline=cfg['bright'] + (255,), width=24)
    g.rounded_rectangle((pad - 4, pad + card.height // 2, pad + card.width + 4, pad + card.height + 4), 40, outline=second + (255,), width=24)
    glow = glow.filter(ImageFilter.GaussianBlur(16))
    bg.paste(glow, (0, 0), glow)
    bg.paste(card, (pad, pad), card)
    return bg


# ---------- court cards ----------
def court_card(rank, suit):
    cfg = SUITS[suit]
    top = Image.open(COURT[rank]).convert('RGB')
    erase_pips(top)
    recolour(top, cfg)
    ink_letter(top, INDEX, cfg['ink'])
    face = assemble(top)
    stamp_pips(face, cfg, [(CORNER, 0.95), (BIG, 0.92)])
    return face


def rot_box(box, W, H):
    x0, y0, x1, y1 = box
    return (W - x1, H - y1, W - x0, H - y0)


def stamp_pips(card, cfg, boxes):
    """Pips in the top half, and their partners in the bottom half: turned upside down as on
    real cards, unless the symbol has a clear 'up' (a 7, BAR, horseshoe...), then kept upright."""
    icon = load_icon(cfg['icon'], cfg.get('neon', False), cfg.get('deep'))
    sc = cfg.get('pipscale', 1.0)
    W, H = card.size
    for box, k in boxes:
        stamp(card, icon, box, cfg['bright'], k * sc)
        stamp(card, icon, rot_box(box, W, H), cfg['bright'], k * sc, 0 if cfg.get('upright') else 180)


# ---------- aces (all code) ----------
def gold_edge(d, w, h):
    d.rounded_rectangle((0, 0, w - 1, h - 1), 30, outline=(176, 120, 60), width=11)
    d.rounded_rectangle((11, 11, w - 12, h - 12), 22, outline=(255, 228, 190), width=2)


def ace(suit, size=(664, 1020)):
    cfg = SUITS[suit]
    w, h = size
    card = Image.new('RGBA', size, CREAM + (255,))
    d = ImageDraw.Draw(card)
    gold_edge(d, w, h)
    # picture frame like the court cards, with a neon edge in the suit colour
    fx0, fy0, fx1, fy1 = 102, 77, w - 103, h - 78
    m = Image.new('L', size, 0)
    ImageDraw.Draw(m).rectangle((fx0, fy0, fx1, fy1), outline=255, width=8)
    card.alpha_composite(tinted(m.filter(ImageFilter.GaussianBlur(6)), cfg['bright'], 0.8))
    d.rectangle((fx0, fy0, fx1, fy1), outline=FRAME_PLUM, width=4)
    # radial glow + gold rings behind the big icon
    cx, cy = w // 2, h // 2
    R = int((fx1 - fx0) * 0.42)
    # casino sunburst inside the frame
    rays = Image.new('L', size, 0)
    rd = ImageDraw.Draw(rays)
    import math
    for i in range(32):
        a0 = i * 2 * math.pi / 32
        a1 = a0 + math.pi / 64
        L = 900
        rd.polygon([(cx, cy), (cx + L * math.cos(a0), cy + L * math.sin(a0)), (cx + L * math.cos(a1), cy + L * math.sin(a1))], fill=255)
    clip = Image.new('L', size, 0)
    ImageDraw.Draw(clip).rectangle((fx0 + 4, fy0 + 4, fx1 - 4, fy1 - 4), fill=255)
    rays = Image.composite(rays, Image.new('L', size, 0), clip).filter(ImageFilter.GaussianBlur(2))
    card.alpha_composite(tinted(rays, cfg['bright'], 0.18))
    disc = Image.new('L', size, 0)
    ImageDraw.Draw(disc).ellipse((cx - R, cy - R, cx + R, cy + R), fill=255)
    card.alpha_composite(tinted(disc, CREAM, 1.0))
    card.alpha_composite(tinted(disc.filter(ImageFilter.GaussianBlur(R // 3)), cfg['bright'], 0.45))
    d.ellipse((cx - R, cy - R, cx + R, cy + R), outline=(205, 160, 80), width=6)
    d.ellipse((cx - R + 14, cy - R + 14, cx + R - 14, cy + R - 14), outline=cfg['ink'], width=2)
    icon = load_icon(cfg['icon'], cfg.get('neon', False), cfg.get('deep'))
    big = int(R * 1.45)
    stamp(card, icon, (cx - big // 2, cy - big // 2, cx + big // 2, cy + big // 2), cfg['bright'], 1.0)
    # corner indices, matched to the King's
    top = Image.new('RGBA', (w, h // 2), (0, 0, 0, 0))
    td = ImageDraw.Draw(top)
    f = ImageFont.truetype(FONT, 96)
    try:
        f.set_variation_by_name('Bold')
    except Exception:
        pass
    bx0, by0, bx1, by1 = INDEX
    tw = td.textbbox((0, 0), 'A', font=f)
    td.text(((bx0 + bx1) // 2 - (tw[2] - tw[0]) // 2 - tw[0], by0 - tw[1] + 4), 'A', font=f, fill=cfg['ink'] + (255,))
    card.alpha_composite(top)
    card.alpha_composite(top.rotate(180), (0, h - h // 2))
    stamp_pips(card, cfg, [(CORNER, 0.95)])
    mask = Image.new('L', size, 0)
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, w - 1, h - 1), 30, fill=255)
    card.putalpha(mask)
    return card


AVATAR_CROP = (100, 60, 540, 500)   # King's head, crown and big pip


def avatar(card, cfg, size=512, crop=AVATAR_CROP):
    """Close-up player avatar: rounded square with the suit's neon edge, readable at icon size."""
    pic = card.crop(crop).resize((size - 40, size - 40), Image.LANCZOS)
    out = Image.new('RGBA', (size, size), (0, 0, 0, 0))
    m = Image.new('L', (size, size), 0)
    ImageDraw.Draw(m).rounded_rectangle((8, 8, size - 9, size - 9), 60, outline=255, width=14)
    out.alpha_composite(tinted(m.filter(ImageFilter.GaussianBlur(8)), cfg['bright'], 1.0))
    inner = Image.new('L', pic.size, 0)
    ImageDraw.Draw(inner).rounded_rectangle((0, 0, pic.width - 1, pic.height - 1), 44, fill=255)
    out.paste(pic, (20, 20), inner)
    d = ImageDraw.Draw(out)
    d.rounded_rectangle((18, 18, size - 19, size - 19), 46, outline=(196, 145, 70), width=8)
    d.rounded_rectangle((26, 26, size - 27, size - 27), 40, outline=cfg['ink'], width=3)
    return out


if __name__ == '__main__':
    import sys
    os.makedirs(OUT, exist_ok=True)
    suits = sys.argv[1:] or list(SUITS)
    for s in suits:
        for rank in COURT:
            c = court_card(rank, s)
            c.save(f'{OUT}/{rank}_{s}.png')
            avatar(c, SUITS[s]).save(f'{OUT}/avatar_{rank}_{s}.png')
            present(c, SUITS[s]).save(f'{OUT}/preview_{rank}_{s}.png')
        a = ace(s)
        a.save(f'{OUT}/A_{s}.png')
        w, h = a.size
        avatar(a, SUITS[s], crop=(w // 2 - 220, h // 2 - 220, w // 2 + 220, h // 2 + 220)).save(f'{OUT}/avatar_A_{s}.png')
        present(a, SUITS[s]).save(f'{OUT}/preview_A_{s}.png')
        print('built', s)
