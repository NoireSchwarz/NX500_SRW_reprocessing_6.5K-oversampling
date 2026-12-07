"""Deterministic train, tuning and held-out sets for the 528x352 AF field."""

import argparse
import hashlib
import io
import json
import random
import tarfile
import xml.etree.ElementTree as ET
from collections import Counter, defaultdict
from pathlib import Path

import numpy as np
from PIL import Image, UnidentifiedImageError

CACHE = Path(__file__).resolve().parent / 'cache'
NANODET_REVISION = 'be9b4a9001d7f9b6fc89c2df31ae8d428e35b4f0'
CLASSES = ('face', 'bird', 'dog', 'cat', 'car', 'bird_head', 'dog_head', 'cat_head')
AF_WIDTH, AF_HEIGHT = 528, 352
WIDTH, HEIGHT = 192, 128


def digest(path, method='sha256'):
    h = hashlib.new(method)
    with path.open('rb') as f:
        for block in iter(lambda: f.read(1024 * 1024), b''):
            h.update(block)
    return h.hexdigest()


def save_resized(raw, name):
    path = CACHE / 'animal-images' / (name + '.jpg')
    if not path.exists():
        with Image.open(io.BytesIO(raw)) as src:
            image = src.convert('RGB')
            image.thumbnail((640, 640), Image.Resampling.LANCZOS)
            image.save(path, quality=93)
    return str(path.relative_to(CACHE))


def pets(reserve=False):
    metadata = {}
    mask_rects = {}
    with tarfile.open(CACHE / 'pet-annotations.tar.gz', 'r|gz') as tar:
        for item in tar:
            name = Path(item.name)
            if not item.isfile() or name.name.startswith('.'):
                continue
            if name.parent.name == 'xmls' and name.suffix == '.xml':
                try:
                    xml = ET.fromstring(tar.extractfile(item).read())
                    sz = xml.find('size')
                    obj = xml.find('object')
                    body = 3 if obj.findtext('name').lower() == 'cat' else 2
                    bounds = obj.find('bndbox')
                    w, h = (int(sz.findtext(k)) for k in ('width', 'height'))
                    x1, y1, x2, y2 = (int(bounds.findtext(k)) for k in ('xmin', 'ymin', 'xmax', 'ymax'))
                    if w > 0 and h > 0 and x2 > x1 and y2 > y1:
                        metadata[name.stem] = (body, [body + 4, x1/w, y1/h, x2/w, y2/h])
                except (AttributeError, ValueError, ET.ParseError):
                    continue
            elif name.parent.name == 'trimaps' and name.suffix == '.png':
                with Image.open(io.BytesIO(tar.extractfile(item).read())) as src:
                    a = np.asarray(src)
                y, x = np.where(a == 1)
                if len(x):
                    h, w = a.shape
                    mask_rects[name.stem] = [float(x.min()/w), float(y.min()/h),
                                             float((x.max()+1)/w), float((y.max()+1)/h)]
    rng = random.Random(284)
    splits = {}
    for cls in (2, 3):
        identifiers = sorted(key for key, (kind, _) in metadata.items() if kind == cls and key in mask_rects)
        rng.shuffle(identifiers)
        chosen=identifiers[1040:1240] if reserve else identifiers[:1040]
        for idx, key in enumerate(chosen):
            splits[key] = 'test' if reserve or idx < 170 else 'train'
    with tarfile.open(CACHE / 'pet-images.tar.gz', 'r|gz') as tar:
        for item in tar:
            path = Path(item.name)
            name = path.stem
            if item.isfile() and path.suffix == '.jpg' and name in splits:
                try:
                    local = save_resized(tar.extractfile(item).read(), 'pet-' + name)
                except UnidentifiedImageError:
                    print('unreadable Oxford image', item.name, flush=True)
                    continue
                cls, head = metadata[name]
                yield {'id': 'pet-' + name, 'source': 'oxford-pet', 'split': splits[name],
                       'path': local,
                       'boxes': [[cls, *mask_rects[name]], head],
                       'supervised': [2, 3, 6, 7]}


def birds(reserve=False):
    filename = CACHE / 'CUB_200_2011.tgz'
    wanted = {'images.txt', 'train_test_split.txt', 'bounding_boxes.txt', 'parts.txt', 'part_locs.txt'}
    fields = {}
    with tarfile.open(filename, 'r|gz') as tar:
        for item in tar:
            name = Path(item.name).name
            if item.isfile() and name in wanted:
                fields[name] = tar.extractfile(item).read().decode().splitlines()
    assert set(fields) == wanted
    ids = dict(line.split(maxsplit=1) for line in fields['images.txt'])
    split = dict(line.split() for line in fields['train_test_split.txt'])
    bounds = {i: tuple(map(float, vals)) for i, *vals in map(str.split, fields['bounding_boxes.txt'])}
    head_names = {'beak', 'crown', 'forehead', 'left eye', 'right eye', 'nape', 'throat'}
    head_parts = {i for i, name in (l.split(maxsplit=1) for l in fields['parts.txt']) if name in head_names}
    parts = defaultdict(list)
    for i, part, x, y, visible in map(str.split, fields['part_locs.txt']):
        if part in head_parts and visible == '1':
            parts[i].append((float(x), float(y)))
    rng = random.Random(936)
    chosen = {}
    for key, count in [('1', 1510), ('0', 250)]:
        group = sorted(i for i in ids if split[i] == key and len(parts[i]) >= 3)
        rng.shuffle(group)
        selection=group[count:count+200] if reserve and key == '0' else group[:count]
        if not reserve or key == '0':
            chosen.update({ids[i]: i for i in selection})
    with tarfile.open(filename, 'r|gz') as tar:
        for item in tar:
            prefix = 'CUB_200_2011/images/'
            name = item.name.removeprefix(prefix)
            if not item.isfile() or not item.name.startswith(prefix) or name not in chosen:
                continue
            i = chosen[name]
            identifier = f'cub-{i}'
            raw = tar.extractfile(item).read()
            with Image.open(io.BytesIO(raw)) as src:
                w, h = src.size
            x, y, bw, bh = bounds[i]
            p = np.array(parts[i])
            lo, hi = p.min(axis=0), p.max(axis=0)
            # Landmarks describe internal features. Pad to include the head around them.
            extent = np.maximum(hi - lo, 2.0)
            px, py = .18 * max(extent), .20 * max(extent)
            box = [max(0.0, lo[0]-px)/w, max(0.0, lo[1]-py)/h,
                   min(w, hi[0]+px)/w, min(h, hi[1]+py)/h]
            yield {'id': identifier, 'source': 'cub-landmark-head', 'split': 'train' if split[i] == '1' else 'test',
                   'path': save_resized(raw, identifier),
                   'boxes': [[1, x/w, y/h, (x+bw)/w, (y+bh)/h], [5, *box]],
                   'supervised': [1, 5]}


def load_records():
    records = json.loads((CACHE / 'open-images.json').read_text(encoding='utf-8'))
    for row in records:
        row['supervised'] = [0, 1, 2, 3, 4]
    (CACHE / 'animal-images').mkdir(exist_ok=True)
    records.extend(pets())
    records.extend(birds())
    by_id = {row['id']: row for row in records}
    assert len(by_id) == len(records)
    for row in records:
        if row['split'] == 'train' and int(hashlib.sha256(row['id'].encode()).hexdigest()[:8], 16) % 11 == 0:
            row['split'] = 'tune'
        for box in row['boxes']:
            box[1:] = [min(1.0, max(0.0, a)) for a in box[1:]]
        row['boxes'] = [box for box in row['boxes'] if box[3] > box[1] and box[4] > box[2]]
    return records


def sample(row, rng=None, stress=None):
    with Image.open(CACHE / row['path']) as image:
        w, h = image.size
        scale = min(WIDTH / w, HEIGHT / h)
        if stress is not None:
            head = next(box for box in row['boxes'] if box[0] >= 5)
            native_side_px = max((head[3]-head[1])*w, (head[4]-head[2])*h)
            scale = min(scale, stress * WIDTH / AF_WIDTH / native_side_px)
        elif rng is not None:
            scale *= rng.uniform(.61, 1.19)
        nw, nh = max(1, round(w*scale)), max(1, round(h*scale))
        image = image.resize((nw, nh), Image.Resampling.BILINEAR)
        x, y = (WIDTH-nw)/2, (HEIGHT-nh)/2
        if rng is not None:
            x += rng.uniform(-abs(x)*.85, abs(x)*.85)
            y += rng.uniform(-abs(y)*.85, abs(y)*.85)
        x, y = int(round(x)), int(round(y))
        bg = Image.new('RGB', (WIDTH, HEIGHT), (114, 114, 114))
        bg.paste(image, (x, y))
        flip = rng is not None and rng.random() < .5
        if flip:
            bg = bg.transpose(Image.Transpose.FLIP_LEFT_RIGHT)
        # The upstream weights use OpenCV's BGR normalization.
        bgr = np.asarray(bg, dtype=np.uint8)[..., ::-1].copy()
        labels = []
        for cls, u1, v1, u2, v2 in row['boxes']:
            l, t, r, b = x+nw*u1, y+nh*v1, x+nw*u2, y+nh*v2
            l, t, r, b = max(0, l), max(0, t), min(WIDTH, r), min(HEIGHT, b)
            if r-l < 1 or b-t < 1:
                continue
            if flip:
                l, r = WIDTH-r, WIDTH-l
            labels.append([cls, l, t, r, b])
    return bgr, labels


def prepare():
    expected = {
        'CUB_200_2011.tgz': '97eceeb196236b17998738112f37df78',
        'pet-images.tar.gz': '5c4f3ee8e5d25df40f4fd59a7f44e54c',
        'pet-annotations.tar.gz': '95a8c909bbe2e81eed6a22bccdf3f68f',
    }
    for name, checksum in expected.items():
        actual = digest(CACHE / name, 'md5')
        if actual != checksum:
            raise ValueError(f'Dataset integrity mismatch ({name}): {actual}')
    records = load_records()
    output = CACHE / 'records.json'
    output.write_text(json.dumps(records), encoding='utf-8')
    print(Counter((row['source'], row['split']) for row in records), flush=True)


if __name__ == '__main__':
    argparse.ArgumentParser(description=__doc__).parse_args()
    prepare()
