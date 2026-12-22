#!/usr/bin/env python3
"""MM-DECKS : les matieres de la face (2026-11-28, Mika : "a la hauteur des autres plugins arp et rytm, je veux quelque
chose de realiste avec aluminium brosse et boutons moog ! et tout le reste meme le jog doit etre realiste").

Rendu hors ligne (numpy + PIL) : relief en champ de hauteur, normales, Blinn-Phong + environnement (ciel en haut, sol en
bas), puis les PNG / JPG dans assets/out, embarques dans le VST3 (CMakeLists.txt). Tout est rendu a 2x les cotes de la
face (l'ecran Retina d'un Mac a 100 %). Les knobs Moog sont ceux de MM-ARP (src/v4/plugin/arp/vknob, les PNG de Mika,
jamais redessines) ; seule la version orange de FILTER est teintee ici.

    python3 plugin/mm-decks/assets/render.py
"""
import json
import os

import numpy as np
from PIL import Image, ImageFilter

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.abspath(os.path.join(HERE, "../../.."))
OUT = os.path.join(HERE, "out")
S = 2  # echelle de rendu
rng = np.random.default_rng(1982)

LIGHT = np.array([-0.35, -0.55, 0.76])  # vers le haut a gauche (y vers le bas)
LIGHT = LIGHT / np.linalg.norm(LIGHT)
VIEW = np.array([0.0, 0.0, 1.0])
HALF = (LIGHT + VIEW) / np.linalg.norm(LIGHT + VIEW)


def save(img, name):
    os.makedirs(OUT, exist_ok=True)
    p = os.path.join(OUT, name)
    if name.endswith(".jpg"):
        img.convert("RGB").save(p, quality=90, optimize=True, progressive=True)
    else:
        img.save(p, optimize=True)
    return p


def blur1d(a, k, axis):
    """Moyenne glissante (boite) le long d'un axe, en boucle."""
    c = np.cumsum(np.concatenate([a, a], axis=axis), axis=axis)
    n = a.shape[axis]
    idx = np.arange(n)
    hi = np.take(c, idx + k, axis=axis)
    lo = np.take(c, idx, axis=axis)
    return (hi - lo) / k


def normals(h, strength):
    gy, gx = np.gradient(h)
    nx, ny = -gx * strength, -gy * strength
    nz = np.ones_like(h)
    l = np.sqrt(nx * nx + ny * ny + nz * nz)
    return nx / l, ny / l, nz / l


def shade(h, albedo, strength=1.0, spec=0.35, shin=30.0, env=0.25, amb=0.35):
    """albedo : HxWx3 (0..1). Rend la lumiere sur le relief h."""
    nx, ny, nz = normals(h, strength)
    ndl = np.clip(nx * LIGHT[0] + ny * LIGHT[1] + nz * LIGHT[2], 0, 1)
    ndh = np.clip(nx * HALF[0] + ny * HALF[1] + nz * HALF[2], 0, 1)
    sky = np.clip(0.5 - 0.5 * ny, 0, 1)  # les faces tournees vers le haut voient le ciel
    col = albedo * (amb + 0.75 * ndl)[..., None] + (spec * ndh ** shin + env * sky * (1 - nz) * 2)[..., None]
    return np.clip(col, 0, 1)


def to_img(rgb, alpha=None):
    a = (np.clip(rgb, 0, 1) * 255 + 0.5).astype(np.uint8)
    if alpha is None:
        return Image.fromarray(a, "RGB")
    al = (np.clip(alpha, 0, 1) * 255 + 0.5).astype(np.uint8)
    return Image.fromarray(np.dstack([a, al]), "RGBA")


def rounded_mask(w, h, r, aa=1.5):
    y, x = np.mgrid[0:h, 0:w] + 0.5
    dx = np.maximum(np.maximum(r - x, x - (w - r)), 0)
    dy = np.maximum(np.maximum(r - y, y - (h - r)), 0)
    d = np.sqrt(dx * dx + dy * dy) - r
    inside_x = (x > r) & (x < w - r)
    inside_y = (y > r) & (y < h - r)
    edge = np.minimum(np.minimum(x, w - x), np.minimum(y, h - y))
    d = np.where(inside_x | inside_y, -edge, d)
    return np.clip(0.5 - d / aa, 0, 1), -d  # masque, distance au bord (positive dedans)


def drop_shadow(alpha, dx, dy, blur, strength):
    im = Image.fromarray((alpha * 255).astype(np.uint8), "L")
    im = im.filter(ImageFilter.GaussianBlur(blur))
    s = np.asarray(im).astype(np.float32) / 255
    s = np.roll(np.roll(s, dy, axis=0), dx, axis=1)
    return s * strength


def composite(rgb, alpha, shadow):
    """Objet par-dessus son ombre portee (noire) : RGBA final, non premultiplie."""
    a = alpha + shadow * (1 - alpha)
    c = np.where(a[..., None] > 1e-4, rgb * alpha[..., None] / np.maximum(a, 1e-4)[..., None], 0)
    return c, a


# ----------------------------------------------------------------------------------------------------------------------
# Aluminium brosse anodise graphite (les plaques)
def brushed_panel(w, h, name, base=(0.083, 0.081, 0.078)):
    W, H = w * S, h * S
    n = rng.standard_normal((H, W)).astype(np.float32)
    fine = blur1d(n, 220, axis=1)  # stries longues horizontales
    fine = (fine - fine.mean()) / (fine.std() + 1e-6)
    n2 = rng.standard_normal((H, W)).astype(np.float32)
    grain = blur1d(n2, 24, axis=1)
    grain = (grain - grain.mean()) / (grain.std() + 1e-6)
    rows = blur1d(rng.standard_normal((H, 1)).astype(np.float32).repeat(1, axis=1), 3, axis=0)
    rows = (rows - rows.mean()) / (rows.std() + 1e-6)
    y, x = np.mgrid[0:H, 0:W].astype(np.float32)
    # reflet large d'un plafonnier : une bande diagonale douce + un degrade du haut vers le bas
    u = (x / W) * 0.65 + (y / H) * 0.35
    sheen = 0.045 * np.exp(-((u - 0.33) ** 2) / 0.02) + 0.02 * np.exp(-((u - 0.78) ** 2) / 0.05)
    grad = 0.02 * (1 - y / H)
    # alu noir (v3, Mika : "le bg alu brosse mais noir !") : les stries plus marquees pour rester visibles dans le sombre
    lum = 1 + 0.12 * fine + 0.06 * grain + 0.03 * rows
    rgb = np.array(base, np.float32)[None, None, :] * lum[..., None] + (sheen + grad)[..., None] * (1 + 0.6 * fine[..., None] * 0.15)
    # chanfrein des bords : clair en haut / a gauche, sombre en bas / a droite
    mask, d = rounded_mask(W, H, 7 * S)
    b = np.clip(d / (3.2 * S), 0, 1)
    edge = 1 - b
    top = (y < H / 2) & True
    light_edge = np.where((x + y * 0.6) < (W + H) * 0.45, 0.16, -0.12)
    rgb = rgb + (edge * light_edge * 0.8)[..., None]
    rgb = rgb * (0.82 + 0.18 * np.clip(d / (1.2 * S), 0, 1))[..., None]
    save(to_img(rgb), name)


# ----------------------------------------------------------------------------------------------------------------------
# Vis cruciforme
def screw():
    R = 7 * S
    N = 2 * R + 4
    y, x = np.mgrid[0:N, 0:N].astype(np.float32) - N / 2 + 0.5
    r = np.sqrt(x * x + y * y)
    alpha = np.clip(R - r + 0.5, 0, 1)
    hgt = np.sqrt(np.clip(1 - (r / R) ** 2, 0, 1)) * 2.5
    slot = ((np.abs(x) < 0.9 * S) | (np.abs(y) < 0.9 * S)) & (r < R * 0.62)
    hgt = np.where(slot, hgt - 2.0, hgt)
    ang = np.arctan2(y, x)
    spun = 1 + 0.08 * np.cos(2 * (ang - 0.8))
    alb = np.dstack([np.full_like(r, 0.42)] * 3) * spun[..., None]
    rgb = shade(hgt, alb, strength=1.2, spec=0.6, shin=40, env=0.3)
    rgb = np.where(slot[..., None], rgb * 0.3, rgb)
    sh = drop_shadow(alpha, 1, 2, 1.5, 0.7)
    c, a = composite(rgb, alpha, sh)
    save(to_img(c, a), "screw.png")


# ----------------------------------------------------------------------------------------------------------------------
# Pads en caoutchouc (eteint, orange, rouge), a la taille de chaque usage
def pad(w, h, name, lit=None, r=4):
    # r = rayon des coins ; les touches rondes de Tuner (apps/tuner, padrd-*.png) = pad(40, 40, ..., r=20), lit=(1, 1, 1) teinte dans l'app
    m = 8 * S
    W, H = (w * S) + 2 * m, (h * S) + 2 * m
    body, d = rounded_mask(w * S, h * S, r * S)
    pd = np.pad(d, m, constant_values=-50)
    pa = np.pad(body, m)
    # relief : un coussin bombe aux bords arrondis
    hgt = np.clip(pd / (3.0 * S), 0, 1) ** 0.6 * 3.0 + np.clip(pd / (12 * S), 0, 1) * 1.0
    tex = blur1d(rng.standard_normal((H, W)).astype(np.float32), 2, axis=1) * 0.025
    if lit is None:
        alb = np.array([0.155, 0.12, 0.10], np.float32)
        spec, shin = 0.10, 12
    else:
        alb = np.array(lit, np.float32)
        spec, shin = 0.25, 18
    albedo = alb[None, None, :] * (1 + tex)[..., None]
    rgb = shade(hgt, albedo, strength=0.9, spec=spec, shin=shin, env=0.12, amb=0.55 if lit else 0.4)
    if lit is not None:
        # lumiere interne : le centre plus clair
        core = np.clip(pd / (h * S * 0.5), 0, 1)
        rgb = np.clip(rgb + (0.25 * core)[..., None] * np.array(lit)[None, None, :], 0, 1)
    sh = drop_shadow(pa, 0, int(3 * S), 3 * S, 0.85)
    glow = 0
    c, a = composite(rgb, pa, sh)
    if lit is not None:
        g = drop_shadow(pa, 0, 0, 6 * S, 0.55)
        ga = g * (1 - a)
        cc = c * a[..., None] + np.array(lit)[None, None, :] * ga[..., None]
        a2 = a + ga
        c = np.where(a2[..., None] > 1e-4, cc / np.maximum(a2, 1e-4)[..., None], 0)
        a = a2
    save(to_img(c, a), name)


# ----------------------------------------------------------------------------------------------------------------------
# Bouton rond en caoutchouc dans sa bague chromee (CUE, PLAY, MACHINES, SYNC)
def round_button(name, R=44):
    m = 10 * S
    Rr = R * S
    N = 2 * Rr + 2 * m
    y, x = np.mgrid[0:N, 0:N].astype(np.float32) - N / 2 + 0.5
    r = np.sqrt(x * x + y * y)
    alpha = np.clip(Rr - r + 0.5, 0, 1)
    ring_in = Rr * 0.86
    # bague : tore chrome ; centre : coussin caoutchouc
    t = np.clip((r - ring_in) / (Rr - ring_in), 0, 1)
    ring_h = np.sin(t * np.pi) * 4
    rub = np.clip((ring_in - r) / (6 * S), 0, 1) ** 0.5 * 3 - 1.0
    hgt = np.where(r >= ring_in, ring_h, rub)
    ang = np.arctan2(y, x)
    chrome = np.array([0.38, 0.37, 0.36], np.float32)[None, None, :] * (1 + 0.15 * np.cos(2 * (ang + 0.9)))[..., None]
    rubber = np.array([0.075, 0.072, 0.07], np.float32)[None, None, :] * np.ones_like(r)[..., None]
    alb = np.where((r >= ring_in)[..., None], chrome, rubber)
    rgb_ring = shade(hgt, alb, strength=1.4, spec=0.8, shin=50, env=0.45, amb=0.35)
    rgb_rub = shade(hgt, alb, strength=1.0, spec=0.06, shin=8, env=0.05, amb=0.5)
    rgb = np.where((r >= ring_in)[..., None], rgb_ring, rgb_rub)
    # fin liseret sombre entre bague et caoutchouc
    gap = np.exp(-((r - ring_in) ** 2) / (0.8 * S) ** 2)
    rgb = rgb * (1 - 0.7 * gap)[..., None]
    sh = drop_shadow(alpha, 0, int(4 * S), 4 * S, 0.85)
    c, a = composite(rgb, alpha, sh)
    save(to_img(c, a), name)


# ----------------------------------------------------------------------------------------------------------------------
# Le jog en vinyle (option B, 2026-11-28, Mika : "le jog wheel n'est pas beau !") : un vrai disque noir qui tourne avec
# la lecture, son etiquette orange MAUDITE MACHINE, un plateau chrome a points stroboscopiques, le reflet fixe par-dessus.
#   jog.png        : le plateau (bague chromee, points, ombre portee), fixe, dans le fond de la face
#   jog-record.png : le disque et son etiquette, tourne a chaque image autour de son centre
#   jog-sheen.png  : le reflet de la lumiere sur les sillons, fixe, par-dessus le disque
#   jog-center.png : le petit verre noir du centre (SYNC), fixe
JOG_R, REC_R, LABEL_R, GLASS_R = 118, 107, 47, 22


def _disc_grid(R, m):
    N = int(2 * (R + m) * S)
    y, x = np.mgrid[0:N, 0:N].astype(np.float32) - N / 2 + 0.5
    return N, x / S, y / S, np.sqrt(x * x + y * y) / S, np.arctan2(y, x)


def jog():
    jrng = np.random.default_rng(33)
    # 1) le plateau chrome et ses points stroboscopiques
    N, x, y, r, ang = _disc_grid(JOG_R, 14)
    alpha = np.clip((JOG_R - r) * S + 0.5, 0, 1)
    t = np.clip((r - 108) / (JOG_R - 108), 0, 1)
    rim_h = np.maximum(np.sin(t * np.pi), 0) ** 0.5 * 3.5
    rim_alb = np.array([0.56, 0.55, 0.53])[None, None, :] * (0.75 + 0.35 * np.abs(np.cos(ang + 0.75)) ** 6)[..., None]
    rim = shade(rim_h * S, rim_alb, strength=1.4, spec=0.9, shin=60, env=0.5, amb=0.4)
    dots = (np.cos(ang * 90) > 0.55) & (np.abs(r - 113) < 1.6)
    rim = np.where(dots[..., None], rim * 0.35, rim)
    rgb = np.where((r >= 108)[..., None], rim, 0.02)  # sous le disque : le noir de la fente
    sh = drop_shadow(alpha, 0, int(7 * S), 8 * S, 0.9)
    c, a = composite(np.clip(rgb, 0, 1), alpha, sh)
    save(to_img(c, a), "jog.png")

    # 2) le disque : sillons fins, plages entre les morceaux, bord releve, etiquette orange (tourne)
    N, x, y, r, ang = _disc_grid(REC_R, 2)
    alpha = np.clip((REC_R - r) * S + 0.5, 0, 1)
    groove = 0.5 + 0.5 * np.cos(r * S * np.pi)
    wob = np.interp(r * 4, np.arange(REC_R * 4 + 8), jrng.standard_normal(REC_R * 4 + 8)) * 0.004
    bands = np.zeros_like(r)
    for rb in (62, 78, 92):
        bands = np.maximum(bands, np.exp(-((r - rb) ** 2) / 0.8))
    vin = 0.038 + 0.018 * groove * (1 - bands) + wob + 0.02 * bands
    vinyl = np.dstack([vin, vin, vin * 1.03])
    edge = np.exp(-((r - (REC_R - 1)) ** 2) / 1.5)
    vinyl = vinyl + (0.06 * edge)[..., None]
    paper = np.array([1.0, 0.416, 0.075])[None, None, :] * (0.9 + 0.012 * jrng.standard_normal(r.shape))[..., None]
    paper = paper * (0.9 + 0.1 * np.clip(1 - r / LABEL_R, 0, 1))[..., None]
    rec = np.where((r < LABEL_R)[..., None], paper, vinyl)
    rec = np.where((np.abs(r - LABEL_R) < 0.6)[..., None], rec * 0.6, rec)  # le bord de l'etiquette
    img = to_img(np.clip(rec, 0, 1), alpha)
    # le texte de l'etiquette, en cercle
    from PIL import ImageDraw, ImageFont
    f = ImageFont.truetype(os.path.join(HERE, "..", "fonts", "SFProDisplay-Bold.otf"), 8 * S)
    txt = "MAUDITE MACHINE  .  VRSTL RECORDS  .  "
    widths = [f.getlength(ch) for ch in txt]
    total = sum(widths)
    cx = cy = img.size[0] / 2
    rad = 35 * S
    acc = 0.0
    for i, ch in enumerate(txt):
        a = -np.pi / 2 + 2 * np.pi * (acc + widths[i] / 2) / total
        acc += widths[i]
        ci = Image.new("RGBA", (24 * S, 24 * S), (0, 0, 0, 0))
        ImageDraw.Draw(ci).text((12 * S, 12 * S), ch, font=f, fill=(20, 12, 8, 255), anchor="mm")
        ci = ci.rotate(-np.degrees(a) - 90, resample=Image.BICUBIC)
        img.alpha_composite(ci, (int(cx + rad * np.cos(a) - 12 * S), int(cy + rad * np.sin(a) - 12 * S)))
    img.save(os.path.join(OUT, "jog-record.png"), optimize=True)

    # 3) le reflet de la lumiere (fixe) : deux lobes sur les sillons, tres peu sur l'etiquette mate
    lobes = np.abs(np.cos(ang + 0.85)) ** 14 * 0.34 + np.abs(np.cos(ang - 0.5)) ** 30 * 0.12
    lobes = lobes * (0.6 + 0.4 * groove) * (1 - 0.5 * bands)
    lobes = lobes + 0.06 * bands * np.abs(np.cos(ang + 0.85)) ** 4 + 0.12 * edge * np.abs(np.cos(ang + 0.8)) ** 3
    lobes = np.where(r < LABEL_R, 0.05 * np.abs(np.cos(ang + 0.85)) ** 6, lobes)
    sa = np.clip(lobes, 0, 1) * alpha
    save(to_img(np.ones_like(np.dstack([r, r, r])) * np.array([0.92, 0.93, 0.96])[None, None, :], sa), "jog-sheen.png")

    # 4) le verre noir du centre et sa bague chromee
    m = 6
    N, x, y, r, ang = _disc_grid(GLASS_R + 3, m)
    alpha = np.clip((GLASS_R + 3 - r) * S + 0.5, 0, 1)
    t = np.clip((r - GLASS_R) / 3, 0, 1)
    h = np.where(r >= GLASS_R, np.sin(t * np.pi) * 3, -1.0)
    chrome = np.array([0.6, 0.59, 0.57])[None, None, :] * (0.75 + 0.35 * np.abs(np.cos(ang + 0.75)) ** 4)[..., None]
    blk = np.array([0.018, 0.018, 0.02])[None, None, :] * np.ones_like(r)[..., None]
    alb = np.where((r >= GLASS_R)[..., None], chrome, blk)
    rgb = shade(h * S, alb, strength=1.0, spec=0.9, shin=60, env=0.45, amb=0.45)
    gl = np.clip(1 - np.sqrt(((x + GLASS_R * 0.25) / (GLASS_R * 0.75)) ** 2 + ((y + GLASS_R * 0.38) / (GLASS_R * 0.5)) ** 2), 0, 1) ** 1.6
    rgb = np.where((r < GLASS_R)[..., None], rgb + (0.09 * gl)[..., None], rgb)
    sh = drop_shadow(alpha, 0, int(2 * S), 2 * S, 0.7)
    c, a = composite(np.clip(rgb, 0, 1), alpha, sh)
    save(to_img(c, a), "jog-center.png")


# ----------------------------------------------------------------------------------------------------------------------
# Le bouchon de fader : plastique noir mat, stries de prise, trait blanc
def fader_cap(name, w=58, h=26):
    m = 8 * S
    W, H = w * S, h * S
    body, d = rounded_mask(W, H, 3 * S)
    y, x = np.mgrid[0:H, 0:W].astype(np.float32)
    hgt = np.clip(d / (3 * S), 0, 1) ** 0.5 * 3
    # stries horizontales de prise, sauf au centre
    ridges = 0.6 * np.sin(y / (1.6 * S) * np.pi) * (np.abs(y - H / 2) > 3.2 * S)
    hgt = hgt + ridges * np.clip(d / (4 * S), 0, 1)
    alb = np.array([0.10, 0.098, 0.095])[None, None, :] * np.ones((H, W))[..., None]
    rgb = shade(hgt, alb, strength=1.0, spec=0.25, shin=25, env=0.25, amb=0.45)
    # la rainure centrale et le trait blanc
    groove = np.abs(y - H / 2) < 2.6 * S
    rgb = np.where((groove & (x > 4 * S) & (x < W - 4 * S))[..., None], 0.02, rgb)
    line = (np.abs(y - H / 2) < 1.05 * S) & (x > 6 * S) & (x < W - 6 * S)
    rgb = np.where(line[..., None], np.array([0.93, 0.92, 0.88])[None, None, :], rgb)
    pa = np.pad(body, m)
    prgb = np.pad(rgb, ((m, m), (m, m), (0, 0)))
    sh = drop_shadow(pa, 0, int(5 * S), 4 * S, 0.9)
    c, a = composite(prgb, pa, sh)
    save(to_img(c, a), name)


# ----------------------------------------------------------------------------------------------------------------------
# Les knobs Moog de MM-ARP (les PNG de Mika) : copies telles quelles + la version orange (FILTER)
def moog_knobs():
    src = os.path.join(REPO, "src/v4/plugin/arp/vknob")
    spec = json.load(open(os.path.join(src, "vknobSpec.json")))
    k1 = Image.open(os.path.join(src, "k1.png")).convert("RGBA")
    k1.save(os.path.join(OUT, "k1.png"))
    for kind, n in (("k3", 256), ("sel", 384)):
        Image.open(os.path.join(src, f"{kind}-mip.png")).convert("RGBA").crop((0, 0, n, n)).save(os.path.join(OUT, f"{kind}.png"))
        Image.open(os.path.join(src, f"{kind}-cap-mip.png")).convert("RGBA").crop((0, 0, n, n)).save(os.path.join(OUT, f"{kind}-cap.png"))
    # FILTER : le corps du k1 teinte orange (la luminance garde le relief), le capuchon metal reste metal
    a = np.asarray(k1).astype(np.float32) / 255
    rgb, al = a[..., :3], a[..., 3]
    lum = rgb.mean(axis=2)
    sat = rgb.max(axis=2) - rgb.min(axis=2)
    cx, cy, R = spec["k1"]["cx"], spec["k1"]["cy"], spec["k1"]["R"]
    yy, xx = np.mgrid[0:a.shape[0], 0:a.shape[1]].astype(np.float32)
    rr = np.sqrt((xx - cx) ** 2 + (yy - cy) ** 2)
    # le capuchon s'arrete a r = 73 (profil de luminance mesure) ; le repere blanc reste blanc
    w = np.clip((rr - 73.5) / 2.0, 0, 1)
    pointer = np.clip((lum - 0.45) / 0.15, 0, 1)
    orange = np.array([0.95, 0.40, 0.11])
    t = np.clip(lum / 0.19, 0, 2.2)
    tinted = orange[None, None, :] * (0.25 + 0.75 * t)[..., None] + (np.clip(lum - 0.25, 0, 1) * 0.8)[..., None]
    tinted = np.clip(tinted, 0, 1)
    tinted = tinted * (1 - pointer[..., None]) + rgb * pointer[..., None]
    out = rgb * (1 - w[..., None]) + tinted * w[..., None]
    save(to_img(out, al), "k1-orange.png")
    json.dump(spec, open(os.path.join(OUT, "knobs.json"), "w"), indent=1)


if __name__ == "__main__":
    os.makedirs(OUT, exist_ok=True)
    for f in os.listdir(OUT) if os.path.isdir(OUT) else []:
        os.remove(os.path.join(OUT, f))  # rien de perime n'est embarque
    brushed_panel(580, 930, "panel-deck.jpg")
    brushed_panel(620, 930, "panel-mixer.jpg")
    screw()
    # v3 (Mika : "les boutons plus gros on voit rien !") : HOT CUE 116 x 58, moyens 70 x 40, carres 56 x 40, petits 40 x 28
    for (w, h, n) in ((116, 58, "padhot"), (70, 40, "padmd"), (56, 40, "padsq"), (40, 28, "padsm")):
        pad(w, h, f"{n}-off.png")
        pad(w, h, f"{n}-on.png", lit=(0.95, 0.45, 0.13))
        pad(w, h, f"{n}-red.png", lit=(0.90, 0.16, 0.10))
    round_button("round.png")
    jog()
    fader_cap("fader.png")
    moog_knobs()
    for f in sorted(os.listdir(OUT)):
        print(f, os.path.getsize(os.path.join(OUT, f)))
