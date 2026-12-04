"""Cut the original Gemini icon sheets (icons on pure black) into separate transparent PNGs.

Solid parts of each icon become fully opaque. Glows and sparkles are "un-multiplied" from the
black, so they become see-through coloured light rather than a dark halo. Over black, every
icon still looks exactly like the original.
"""
import os
import numpy as np
from PIL import Image
from scipy import ndimage

HERE = os.path.dirname(os.path.abspath(__file__))
SRC = os.path.join(HERE, 'hires_src')
OUT = os.path.join(HERE, 'hires')

SHEETS = {
    'sheet1.jpg': [['icon_coin', 'icon_seven', 'icon_bell', 'icon_lemon'],
                   ['icon_cherry', 'icon_bar', 'icon_diamond', 'icon_clover']],
    'sheet2.jpg': [['icon_barblue', 'icon_melon', 'icon_grapes', 'icon_crown'],
                   ['icon_horseshoe', 'icon_star', 'icon_orange', 'icon_heart']],
    'shield.jpg': [['icon_shield']],
    'sword.jpg': [['icon_sword']],
}
NEON = {'icon_seven', 'icon_heart', 'icon_barblue'}   # lit tubes: no hole filling


# Per-icon tweaks: sparkly icons need a higher "solid" threshold so their warm glow isn't
# treated as part of the object (it showed as a brown smudge on cream); the cherry keeps the
# big gap between its stems see-through.
SOLID = {'icon_coin': 0.5, 'icon_star': 0.5, 'icon_diamond': 0.5, 'icon_shield': 0.4, 'icon_sword': 0.12}
KEEP_BIG_HOLES = {'icon_cherry'}


def cut(rgb, name, hole_frac=0.03):
    f = rgb.astype(np.float32) / 255
    f = np.clip((f - 0.035) / 0.965, 0, 1)            # JPEG black is not quite black
    m = f.max(axis=2)
    # keep only the main object (a neighbour's glow can creep over the cell edge)
    lab, n = ndimage.label(ndimage.binary_dilation(m > 0.03, iterations=6))
    if n > 1:
        sizes = ndimage.sum(np.ones_like(m), lab, range(1, n + 1))
        keep = lab == 1 + int(np.argmax(sizes))
        f = f * keep[..., None]; m = m * keep
    S = m > SOLID.get(name, 0.22)
    if name not in NEON:
        filled = ndimage.binary_fill_holes(S)
        if name in KEEP_BIG_HOLES:
            holes, n = ndimage.label(filled & ~S)
            if n:
                sizes = ndimage.sum(np.ones_like(m), holes, range(1, n + 1))
                big = np.isin(holes, 1 + np.flatnonzero(sizes > hole_frac * S.sum()))
                filled = filled & ~big
        S = filled
    # edge pixels: alpha = how much of the pixel the object covers (its brightness compared
    # with the object just inside), so the edge is neither a dark rim nor a pale fringe
    Sin = ndimage.binary_erosion(S, iterations=1)
    num = ndimage.uniform_filter(m * Sin, 5)
    den = ndimage.uniform_filter(Sin.astype(np.float32), 5)
    obj = np.where(den > 0.02, num / np.maximum(den, 1e-4), 0)
    cover = np.where(obj > 0, np.clip(m / np.maximum(obj, 1e-4), 0, 1), 0)
    a = np.where(Sin, 1.0, np.maximum(cover, m))       # glow and sparkle: light, un-multiplied
    a = np.where(m < 0.03, 0, a)
    col = np.clip(f / np.maximum(a, 1e-4)[..., None], 0, 1)
    out = np.dstack([col * 255, a * 255]).astype(np.uint8)
    im = Image.fromarray(out, 'RGBA')
    x0, y0, x1, y1 = Image.fromarray((a > 0.06).astype(np.uint8) * 255).getbbox()
    p = 4
    return im.crop((max(0, x0 - p), max(0, y0 - p), min(im.width, x1 + p), min(im.height, y1 + p)))


if __name__ == '__main__':
    os.makedirs(OUT, exist_ok=True)
    for sheet, grid in SHEETS.items():
        im = np.array(Image.open(os.path.join(SRC, sheet)).convert('RGB'))
        H, W = im.shape[:2]
        rows, cols = len(grid), len(grid[0])
        for r, row in enumerate(grid):
            for c, name in enumerate(row):
                cell = im[r * H // rows:(r + 1) * H // rows, c * W // cols:(c + 1) * W // cols]
                ic = cut(cell, name)
                ic.save(os.path.join(OUT, name + '.png'))
                print(name, ic.size)
