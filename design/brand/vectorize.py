# Redraws the chosen Ruby (take K1) as clean vector parts for rigging.
# For each pose it snaps the artwork to Ruby's flat palette, cuts it into parts along the natural joins,
# extends each part under the one that covers it (so parts can move without gaps), traces every part
# with vtracer, and writes ruby-<pose>.svg plus ruby-rig.json (pivots and eye outlines for blinks).
# Run from this folder: uv run --no-project --with vtracer --with resvg-py --with pillow --with numpy --with scipy python vectorize.py
import io, json, os, re, tempfile
import numpy as np, vtracer
from PIL import Image, ImageDraw
from scipy import ndimage as ndi

HERE = os.path.dirname(os.path.abspath(__file__))
SRC = os.path.join(HERE, 'source')

# Ruby's palette, sampled from take K1. Every pixel snaps to one of these, so each colour traces as clean regions.
PALETTE = {
    'pink': '#E9B8AD', 'ivory': '#F7EADC', 'ivory-shade': '#E5D2C0', 'sand': '#DEBC95', 'sand-shade': '#D2AE86',
    'outline': '#8A6646', 'dark': '#3E2A1E', 'streak': '#B8653F', 'light': '#FFFFFF',
}
NAMES = list(PALETTE)
RGB = np.array([[int(v[i:i + 2], 16) for i in (1, 3, 5)] for v in PALETTE.values()], float)

# Head outlines in source pixels. Where an edge runs through fur it is the cut between parts:
# the ear cuts follow where each ear meets the skull, the lower edge runs just under the chin line.
# Everything outside the silhouette is ignored, so the other edges can be loose.
# The right cut keeps clear of the eye's outer corner, so no eye pixel lands in the ear.
# At the cheek the cut crosses the ear's outer outline where it meets the cheek, so the cheek keeps its own outline.
# At the crown each cut crosses the ear's inner outline just before it meets the head, so the whole outline turns
# with the ear and the head keeps no stub of it. `roots` are those crossings: the ears relax outwards about them.
POSES = {
    'bust': dict(src='k1-listening.png', ear_y=760, neck=(640, 860),
                 head=[(572, 440), (674, 440), (679, 466), (691, 473), (704, 482), (740, 510), (785, 560), (826, 618), (849, 672), (858, 676), (872, 682), (877, 706), (902, 718), (922, 724),
                       (878, 782), (785, 842), (712, 872), (600, 842), (512, 820), (448, 792), (378, 744), (405, 722), (418, 690), (440, 630),
                       (470, 570), (505, 520), (540, 492), (552, 479), (564, 464)],
                 roots={'ear-left': (558, 471), 'ear-right': (685, 469)},
                 cuts={'ear-left': [(548, 482), (505, 520), (470, 570), (440, 630), (418, 690), (405, 722)],
                       'ear-right': [(690, 476), (740, 510), (785, 560), (826, 618), (849, 672), (860, 686)]}),
    'seated': dict(src='k1-seated.png', ear_y=560, neck=(670, 650),
                   head=[(606, 330), (696, 330), (699, 351), (714, 361), (725, 372), (735, 390), (770, 425), (800, 465), (830, 505), (831, 519), (840, 532), (855, 545), (880, 557),
                         (838, 596), (770, 630), (698, 654), (597, 619), (512, 604), (470, 576), (455, 560), (480, 548), (495, 520), (510, 485),
                         (535, 440), (565, 400), (586, 377), (590, 366), (603, 359)],
                   roots={'ear-left': (596, 363), 'ear-right': (707, 357)},
                   cuts={'ear-left': [(595, 374), (565, 400), (535, 440), (510, 485), (495, 520), (480, 548)],
                         'ear-right': [(702, 364), (735, 390), (770, 425), (800, 465), (830, 505), (832, 524)]}),
}
OUTLINE_WIDTH = 9  # the art's outline, in source pixels


def snap(rgba):
    """Labels every pixel with its nearest palette colour, then removes texture noise."""
    labels = ((rgba[..., None, :3] - RGB[None, None]) ** 2).sum(-1).argmin(-1)
    alpha = rgba[..., 3] > 128
    sand, shade = NAMES.index('sand'), NAMES.index('sand-shade')
    # The two sand tones are close and the source is faintly textured: settle each area on its majority tone.
    is_sand, is_shade = ndi.uniform_filter((labels == sand).astype(float), 61), ndi.uniform_filter((labels == shade).astype(float), 61)
    either = (labels == sand) | (labels == shade)
    labels[either] = np.where(is_sand[either] >= is_shade[either], sand, shade)
    labels[~alpha] = -1
    # Fold specks into the colour around them: tiny ones of any colour, and leftover sand blotches.
    for _ in range(2):
        for value in range(len(NAMES)):
            parts, n = ndi.label(labels == value)
            if not n: continue
            sizes = ndi.sum(np.ones_like(parts), parts, range(1, n + 1))
            for i in np.where(sizes < (4000 if value in (sand, shade) else 120))[0]:
                blob = parts == i + 1
                ring = labels[ndi.binary_dilation(blob, iterations=2) & ~blob]
                ring = ring[(ring >= 0) & (ring != value)]
                if ring.size: labels[blob] = np.bincount(ring).argmax()
    return labels, alpha


def polygon(points, shape):
    m = Image.new('L', (shape[1], shape[0]), 0); ImageDraw.Draw(m).polygon(points, fill=255)
    return np.array(m) > 0


def extend(labels, part, grown):
    """Fills the hidden area `grown` with the part's own nearest colours, so the part can move without a gap."""
    grown = grown & ~part
    _, (iy, ix) = ndi.distance_transform_edt(~part, return_indices=True)
    out = np.where(part, labels, -1)
    out[grown] = labels[iy[grown], ix[grown]]
    return out


def trace(labels, binary=False):
    """Traces a label image (-1 is empty) with vtracer and returns its <path> elements."""
    rgba = np.zeros(labels.shape + (4,), np.uint8)
    rgba[labels >= 0, :3] = RGB[labels[labels >= 0]]
    rgba[labels >= 0, 3] = 255
    if binary:  # black shape on opaque white, which is what binary mode expects
        rgba[..., :3] = np.where(labels[..., None] >= 0, 0, 255); rgba[..., 3] = 255
    with tempfile.TemporaryDirectory() as tmp:
        src, dst = os.path.join(tmp, 'in.png'), os.path.join(tmp, 'out.svg')
        Image.fromarray(rgba, 'RGBA').save(src)
        vtracer.convert_image_to_svg_py(src, dst, colormode='binary' if binary else 'color', hierarchical='stacked', mode='spline',
                                        filter_speckle=4, color_precision=8, layer_difference=8, corner_threshold=60,
                                        length_threshold=4.0, max_iterations=10, splice_threshold=45, path_precision=1)
        svg = open(dst).read()
    return re.findall(r'<path[^>]*/>', svg)


def smooth(points):
    """A Catmull-Rom curve through the points, as SVG path data."""
    p = [points[0]] + points + [points[-1]]
    d = f'M{p[1][0]} {p[1][1]}'
    for i in range(1, len(p) - 2):
        (x0, y0), (x1, y1), (x2, y2), (x3, y3) = p[i - 1], p[i], p[i + 1], p[i + 2]
        d += f' C{x1 + (x2 - x0) / 6:.1f} {y1 + (y2 - y0) / 6:.1f} {x2 - (x3 - x1) / 6:.1f} {y2 - (y3 - y1) / 6:.1f} {x2} {y2}'
    return d


def build(name, spec):
    rgba = np.array(Image.open(os.path.join(SRC, spec['src'])).convert('RGBA')).astype(float)
    labels, alpha = snap(rgba)
    h, w = labels.shape
    yy, xx = np.mgrid[0:h, 0:w]
    head = alpha & polygon(spec['head'], labels.shape)
    centre = np.mean([p[0] for p in spec['head']])
    rest = alpha & ~head
    ears = {'ear-left': rest & (yy < spec['ear_y']) & (xx < centre), 'ear-right': rest & (yy < spec['ear_y']) & (xx >= centre)}
    body = rest & (yy >= spec['ear_y'])

    # Eyes: the two largest dark shapes in the head; each eye is its whole outlined almond.
    dark, n = ndi.label(head & (labels == NAMES.index('dark')))
    sizes = ndi.sum(np.ones_like(dark), dark, range(1, n + 1))
    eyes = sorted((ndi.binary_fill_holes(dark == i + 1) for i in np.argsort(sizes)[-2:]), key=lambda m: np.where(m)[1].mean())
    face = labels.copy()
    for eye in eyes:  # the face under each eye becomes plain ivory, so eyelids and glances have skin to show
        face[ndi.binary_dilation(eye, iterations=3) & head] = NAMES.index('ivory')

    pivots = {'head': list(spec['neck']), 'body': [int(np.where(body)[1].mean()), int(np.where(body)[0].max())]}
    for e in ears: pivots[e] = [round(float(v), 1) for v in np.mean(spec['cuts'][e], axis=0)]

    def disk(centre, radius): return (xx - centre[0]) ** 2 + (yy - centre[1]) ** 2 < radius ** 2
    def part(image): return ''.join(trace(image))
    # Hidden extensions: each ear gets a round root around its pivot (a disk turning about its own centre
    # never pokes out) plus a thin band along its cut; the body continues a little under the chin.
    # Extensions stay clear of the head's own outer edge, so moving a part never pushes them past the silhouette.
    inside = head & ~ndi.binary_dilation(~alpha, iterations=14)  # away from the background, not from the cuts
    ear_svg = {e: part(extend(labels, m, inside & (disk(pivots[e], 115) | ndi.binary_dilation(m, iterations=10)))) for e, m in ears.items()}
    # The body never moves with the head, so its neck continues straight up under the chin (each column keeps the
    # colour just below its top edge): a tilt then shows more neck, never a gap or a smear beside the cheek.
    neck = np.where(body, labels, -1)
    top = np.where(body.any(0), body.argmax(0), h)
    under = head & ~ndi.binary_dilation(~alpha, iterations=4)
    for x in np.where(top < h)[0]:
        y0 = top[x]; source = labels[min(y0 + 3, h - 1), x] if body[min(y0 + 3, h - 1), x] else labels[y0, x]
        rows = np.arange(max(0, y0 - 60), y0)
        neck[rows[under[rows, x]], x] = source
    body_svg = part(neck)
    # Outline along each ear cut, under the ears: hidden at rest, it edges the skull when an ear swings away.
    # Clipped to the head's own outline, so the stroke never pokes past the cheeks or the crown.
    clip = ''.join(trace(np.where(ndi.binary_dilation(head, iterations=OUTLINE_WIDTH // 2), 0, -1), binary=True))
    cuts = (f'<clipPath id="{name}-cut-clip">{clip}</clipPath><g clip-path="url(#{name}-cut-clip)">' +
            ''.join(f'<path d="{smooth(spec["cuts"][e])}" fill="none" stroke="{PALETTE["outline"]}" stroke-width="{OUTLINE_WIDTH}" '
                    f'stroke-linecap="round"/>' for e in ears) + '</g>')
    eyes_svg = ''.join(f'<g id="eye-{side}">{part(np.where(eye, labels, -1))}</g>' for side, eye in zip(('left', 'right'), eyes))
    # Ears, face and eyes move with the head, so they nest inside it.
    groups = [f'<g id="body">{body_svg}</g>', '<g id="head-group">', f'<g id="ear-cuts">{cuts}</g>',
              *(f'<g id="{e}">{ear_svg[e]}</g>' for e in ears), f'<g id="head">{part(np.where(head, face, -1))}</g>',
              # The same outline again over the head, invisible at rest: the rig fades it in as the ears relax
              # sideways, so the skull keeps its edge where an ear passes behind it.
              f'<g id="ear-cuts-top" opacity="0">{cuts[cuts.index("</clipPath>") + 11:]}</g>', eyes_svg, '</g>']

    # Rig data: pivots where each part joins its parent, and each eye's outline as columns for drawing lids.
    rig = {'size': [w, h], 'pivots': pivots, 'eyes': {}, 'ears': {}}
    # Each ear's root and the turn that stands its long axis (root to tip) upright, for foreshortening along it.
    for e, m in ears.items():
        root, (ys, xs) = spec['roots'][e], np.where(m)
        far = ((xs - root[0]) ** 2 + (ys - root[1]) ** 2).argmax()
        rig['ears'][e] = {'root': list(root), 'axis': round(float(np.degrees(np.arctan2(ys[far] - root[1], xs[far] - root[0]))) + 90, 1)}
    for side, eye in zip(('left', 'right'), eyes):
        cols = np.where(eye.any(0))[0]
        rig['eyes'][side] = [[int(x), int(np.where(eye[:, x])[0].min()), int(np.where(eye[:, x])[0].max())] for x in range(cols.min(), cols.max() + 1, 3)]
    # Frame the artwork tightly; coordinates stay in source pixels, so the rig data matches the SVG.
    ys, xs = np.where(alpha); x0, y0, x1, y1 = xs.min() - 12, ys.min() - 12, xs.max() + 12, ys.max() + 12
    rig['frame'] = [int(x0), int(y0), int(x1 - x0), int(y1 - y0)]
    svg = (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="{x0} {y0} {x1 - x0} {y1 - y0}" width="{x1 - x0}" height="{y1 - y0}">'
           f'<title>Ruby, {name}</title>' + ''.join(groups) + '</svg>\n')
    return svg, rig


if __name__ == '__main__':
    rigs = {}
    for name, spec in POSES.items():
        svg, rigs[name] = build(name, spec)
        open(os.path.join(HERE, f'ruby-{name}.svg'), 'w').write(svg)
        print(name, f'{len(svg) // 1024} KB', svg.count('<path'), 'paths')
    json.dump({'palette': PALETTE, **rigs}, open(os.path.join(HERE, 'ruby-rig.json'), 'w'), separators=(',', ':'))
