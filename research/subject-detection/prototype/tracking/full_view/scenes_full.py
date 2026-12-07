"""Repeatable 528x352 scenes for training and testing full-view acquisition."""

import csv
import hashlib
import json
from pathlib import Path
import random
import sys

import numpy as np
from PIL import Image, ImageOps

HERE = Path(__file__).resolve().parent
TRACKING = HERE.parent
sys.path.insert(0, str(TRACKING))
from scenes import AF_W, AF_H, CACHE, nv12, records
from data import birds

SIZE = (288, 192)
FIELD = (AF_W, AF_H)
ARTIFACTS = TRACKING / 'results/full-view-v2'
PREVIOUS = TRACKING / 'results/follow-v2'
RESERVED = HERE / 'holdout-ids.json'
TREE_LABELS = {'/m/07j7r', '/m/05s2s', '/m/025nd'}
HIDE_FRAME, RETURN_FRAME, CLIP_FRAMES = 15, 22, 34


def first_box(row, label):
    return next(b for b in row['boxes'] if b[0] == label)


def read_image(row):
    with Image.open(CACHE / row['path']) as source:
        return source.convert('RGB')


def tree_rows(split):
    """Select cached Open Images scenes with tree/plant annotations and no bird box."""
    source = 'test' if split == 'test' else 'validation'
    rows = {r['id'].rsplit('-', 1)[-1]: r for r in records(split)
            if r['id'].startswith(f'oi-{source}-') and not any(b[0] == 1 for b in r['boxes'])}
    chosen = set()
    with (CACHE / f'oi-{source}.csv').open(encoding='utf-8', newline='') as stream:
        for annotation in csv.DictReader(stream):
            if annotation['ImageID'] in rows and annotation['LabelName'] in TREE_LABELS:
                chosen.add(annotation['ImageID'])
    return [rows[key] for key in sorted(chosen)]


def fit_field(image, size, align=(.5, .5)):
    return ImageOps.fit(image, size, Image.Resampling.BILINEAR, centering=align)


def full_scene(row, size=FIELD, rng=None):
    image = read_image(row)
    w, h = size
    iw, ih = image.size
    scale = min(w / iw, h / ih)
    if rng:
        scale *= rng.uniform(.8, 1.22)
    nw, nh = max(1, round(iw * scale)), max(1, round(ih * scale))
    x, y = (w - nw) // 2, (h - nh) // 2
    if rng:
        x += round(rng.uniform(-.72, .72) * abs(x))
        y += round(rng.uniform(-.72, .72) * abs(y))
    canvas = Image.new('RGB', size, (114,) * 3)
    canvas.paste(image.resize((nw, nh), Image.Resampling.BILINEAR), (x, y))
    boxes = []
    for kind, l, t, r, b in row['boxes']:
        box = (kind, max(0, x + l * nw), max(0, y + t * nh),
               min(w, x + r * nw), min(h, y + b * nh))
        if box[3] - box[1] >= 2 and box[4] - box[2] >= 2:
            boxes.append(box)
    return canvas, boxes


def subject_scene(row, background, side, center, size=FIELD, context=.42, label=1):
    """Place an entire annotated subject in a static scene at a controlled native size."""
    source = read_image(row)
    sw, sh = source.size
    _, l, t, r, b = first_box(row, label)
    l, t, r, b = l * sw, t * sh, r * sw, b * sh
    extent = max(r - l, b - t)
    margin = context * extent
    x0, y0 = max(0, int(l - margin)), max(0, int(t - margin))
    x1, y1 = min(sw, int(r + margin + 1)), min(sh, int(b + margin + 1))
    sx, sy = size[0] / AF_W, size[1] / AF_H
    scale = side / extent
    pw, ph = max(2, round((x1 - x0) * scale * sx)), max(2, round((y1 - y0) * scale * sy))
    xs, ys = pw / (x1 - x0), ph / (y1 - y0)
    image = source.crop((x0, y0, x1, y1)).resize((pw, ph), Image.Resampling.LANCZOS)
    x = round(center[0] * sx - ((l + r) / 2 - x0) * xs)
    y = round(center[1] * sy - ((t + b) / 2 - y0) * ys)
    # Feather the context around the bird, so a pasted rectangle is a weak cue.
    xx, yy = np.meshgrid(np.arange(pw) + .5, np.arange(ph) + .5)
    xdist = np.minimum(xx / max(1, (l - x0) * xs), (pw - xx) / max(1, (x1 - r) * xs))
    ydist = np.minimum(yy / max(1, (t - y0) * ys), (ph - yy) / max(1, (y1 - b) * ys))
    mask = Image.fromarray(np.rint(np.clip(np.minimum(xdist, ydist), 0, 1) * 255).astype(np.uint8))
    canvas = background.copy()
    canvas.paste(image, (x, y), mask)
    truth = []
    for kind, l, t, r, b in row['boxes']:
        if kind in (label, label + 4):
            truth.append((kind, x + (l * sw - x0) * xs, y + (t * sh - y0) * ys,
                          x + (r * sw - x0) * xs, y + (b * sh - y0) * ys))
    return canvas, truth


def bgr_from_field(image, size=SIZE):
    """Match the C NV12 centre sampler for INT8 calibration."""
    pixels = nv12(image)
    assert image.size == FIELD
    y = (2 * np.arange(size[1]) + 1) * AF_H // (2 * size[1])
    x = (2 * np.arange(size[0]) + 1) * AF_W // (2 * size[0])
    lum = (pixels[:AF_H * AF_W].reshape(AF_H, AF_W)[np.ix_(y, x)].astype(np.int32) - 16).clip(0, 239) * 298
    uv = pixels[AF_H * AF_W:].reshape(AF_H // 2, AF_W)
    u = uv[np.ix_(y // 2, x & ~1)].astype(np.int32) - 128
    v = uv[np.ix_(y // 2, (x & ~1) + 1)].astype(np.int32) - 128
    return np.stack(((lum + 516 * u + 128) >> 8,
                     (lum - 100 * u - 208 * v + 128) >> 8,
                     (lum + 409 * v + 128) >> 8), axis=-1).clip(0, 255).astype(np.uint8)


def paired_position(identifier):
    """Keep a reserved bird and background at the same coordinates at both scales."""
    code = int.from_bytes(hashlib.sha256(identifier.encode()).digest()[:8], 'little')
    rng = random.Random(code)
    anchors = ((264, 176), (49, 59), (476, 60), (72, 285), (472, 286))
    x, y = anchors[rng.randrange(len(anchors))]
    return (x + rng.randint(-8, 8), y + rng.randint(-8, 8))


def check_split(train, held):
    assert {row['id'] for row in train}.isdisjoint(row['id'] for row in held)
    assert {row['path'] for row in train}.isdisjoint(row['path'] for row in held)


def heldout_birds():
    identifiers = json.loads(RESERVED.read_text(encoding='utf-8'))['cub-landmark-head']
    rows = {r['id']: r for r in birds(reserve=True)}
    return [rows[identifier] for identifier in identifiers]


def moving_bird_clip(row, backdrop):
    for i in range(CLIP_FRAMES):
        if HIDE_FRAME <= i < RETURN_FRAME:
            yield nv12(backdrop), None
        else:
            x = 105 + 5 * i if i < HIDE_FRAME else 433 - 6 * (i - RETURN_FRAME)
            picture, truth = subject_scene(row, backdrop, 96, (x, 170))
            yield nv12(picture), truth
