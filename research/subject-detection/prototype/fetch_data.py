"""Fetch the upstream assets for the offline prototype. All paths are local to this folder."""

import concurrent.futures
import csv
import io
import json
import random
import threading
import time

import requests
from PIL import Image, UnidentifiedImageError

from data import CACHE, NANODET_REVISION

MODELS = {
    'nanodet.zip': f'https://codeload.github.com/RangiLyu/nanodet/zip/{NANODET_REVISION}',
    'nanodet_m_0.5x.ckpt': 'https://drive.usercontent.google.com/download?id=1rMHkD30jacjRpslmQja5jls86xd0YssR&export=download&confirm=t',
    'pet-images.tar.gz': 'https://thor.robots.ox.ac.uk/~vgg/data/pets/images.tar.gz',
    'pet-annotations.tar.gz': 'https://thor.robots.ox.ac.uk/~vgg/data/pets/annotations.tar.gz',
    'CUB_200_2011.tgz': 'https://data.caltech.edu/records/65de6-vp158/files/CUB_200_2011.tgz?download=1',
    'oi-classes.csv': 'https://storage.googleapis.com/openimages/v7/oidv7-class-descriptions-boxable.csv',
    'oi-validation.csv': 'https://storage.googleapis.com/openimages/v5/validation-annotations-bbox.csv',
    'oi-test.csv': 'https://storage.googleapis.com/openimages/v5/test-annotations-bbox.csv',
}
LABELS = ('Human face', 'Bird', 'Dog', 'Cat', 'Car')
SESSIONS = threading.local()


def fetch_file(name):
    path = CACHE / name
    if path.exists():
        return
    url = MODELS[name]
    temporary = path.with_suffix(path.suffix + '.part')
    for attempt in range(3):
        try:
            with requests.get(url, timeout=(12, 50), stream=True) as response:
                response.raise_for_status()
                if 'text/html' in response.headers.get('Content-Type', ''):
                    raise ValueError(f'HTML returned for {name}')
                with temporary.open('wb') as output:
                    for chunk in response.iter_content(1024 * 1024):
                        output.write(chunk)
            temporary.replace(path)
            print('download', name, path.stat().st_size, flush=True)
            return
        except (requests.RequestException, ValueError) as error:
            if attempt == 2:
                raise RuntimeError(f'{name}: {error}') from error
            time.sleep(attempt + 1)


def open_images_records(split, n):
    classes = {mid: cls for mid, cls in csv.reader((CACHE / 'oi-classes.csv').open(encoding='utf-8'))}
    selected = {mid: LABELS.index(cls) for mid, cls in classes.items() if cls in LABELS}
    assert len(selected) == len(LABELS), selected
    records = {}
    with (CACHE / f'oi-{split}.csv').open(encoding='utf-8', newline='') as file:
        for row in csv.DictReader(file):
            if row['LabelName'] not in selected or row['IsGroupOf'] == '1' or row['IsDepiction'] == '1':
                continue
            coordinates = [float(row[key]) for key in ('XMin', 'YMin', 'XMax', 'YMax')]
            records.setdefault(row['ImageID'], []).append([selected[row['LabelName']], *coordinates])

    rng = random.Random(92531 if split == 'validation' else 62117)
    identifiers = sorted(records)
    rng.shuffle(identifiers)
    subset = set()
    for class_id in range(len(LABELS)):
        matching = [item for item in identifiers if any(box[0] == class_id for box in records[item])]
        subset.update(matching[:n])
    return [(split, identifier, records[identifier]) for identifier in sorted(subset)]


def fetch_image(record):
    split, identifier, boxes = record
    path = CACHE / 'oi-images' / f'{split}-{identifier}.jpg'
    if not path.exists():
        url = f'https://open-images-dataset.s3.amazonaws.com/{split}/{identifier}.jpg'
        if not hasattr(SESSIONS, 'session'):
            SESSIONS.session = requests.Session()
        for attempt in range(3):
            try:
                response = SESSIONS.session.get(url, timeout=(10, 25))
                response.raise_for_status()
                with Image.open(io.BytesIO(response.content)) as image:
                    image = image.convert('RGB')
                    image.thumbnail((640, 640), Image.Resampling.LANCZOS)
                    temporary = path.with_suffix('.part')
                    image.save(temporary, format='JPEG', quality=93)
                    temporary.replace(path)
                break
            except (requests.RequestException, UnidentifiedImageError, OSError):
                if attempt == 2:
                    print('missing image', split, identifier, flush=True)
                    return None
                time.sleep(attempt + .2)
    return {'id': f'oi-{split}-{identifier}', 'path': str(path.relative_to(CACHE)), 'boxes': boxes,
            'source': 'open-images', 'split': 'train' if split == 'validation' else 'test'}


def open_images():
    for name in ('oi-classes.csv', 'oi-validation.csv', 'oi-test.csv'):
        fetch_file(name)
    (CACHE / 'oi-images').mkdir(exist_ok=True)
    inputs = open_images_records('validation', 350) + open_images_records('test', 110)
    result = []
    with concurrent.futures.ThreadPoolExecutor(max_workers=16) as executor:
        for index, record in enumerate(executor.map(fetch_image, inputs), 1):
            if record:
                result.append(record)
            if index % 200 == 0:
                print(f'Open Images {index}/{len(inputs)}', flush=True)
    path = CACHE / 'open-images.json'
    path.write_text(json.dumps(result), encoding='utf-8')
    print('Open Images available', len(result), '/', len(inputs), flush=True)


if __name__ == '__main__':
    CACHE.mkdir(exist_ok=True)
    jobs = {key: key for key in MODELS if not key.startswith('oi-')}
    with concurrent.futures.ThreadPoolExecutor(max_workers=7) as executor:
        results = {executor.submit(fetch_file, name): name for name in jobs}
        results[executor.submit(open_images)] = 'Open Images'
        errors = []
        for future in concurrent.futures.as_completed(results):
            try:
                future.result()
            except Exception as error:
                errors.append(f'{results[future]}: {error}')
                print(errors[-1], flush=True)
    if errors:
        raise SystemExit('\n'.join(errors))
