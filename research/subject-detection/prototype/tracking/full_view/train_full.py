"""Train a 288x192 class-agnostic proposal net with the existing NanoDet loss."""

import argparse
from collections import Counter
import json
from pathlib import Path
import random
import time

import numpy as np
from PIL import Image
import torch
from torch import nn

from scenes_full import (ARTIFACTS, FIELD, SIZE, TRACKING, bgr_from_field, subject_scene,
                         check_split, fit_field, full_scene, heldout_birds, read_image,
                         records, tree_rows)
from export_int8 import export
from model import (BINS, CLASSES, DepthwiseConvModule, NanoDet, PAN, STRIDES, flat,
                   load, normalize, priors)
from train import criterion, target_batch

TEACHER = TRACKING / 'results/model.pt'


class ThinHead(nn.Module):
    def __init__(self, width):
        super().__init__()
        self.cls_convs = nn.ModuleList(
            nn.Sequential(DepthwiseConvModule(width, width, 3, padding=1, activation='LeakyReLU'))
            for _ in STRIDES
        )
        self.gfl_cls = nn.ModuleList(nn.Conv2d(width, 1 + 4 * BINS, 1) for _ in STRIDES)
        for layer in self.gfl_cls:
            with torch.no_grad():
                layer.bias[0] = -4.0

    def forward(self, features):
        return tuple(layer(block(x)) for x, block, layer in zip(features, self.cls_convs, self.gfl_cls))


class FullView(NanoDet):
    def __init__(self):
        super().__init__()
        self.backbone.stage2 = self.backbone.stage2[:2]
        self.backbone.stage3 = self.backbone.stage3[:2]
        self.backbone.stage4 = self.backbone.stage4[:1]
        self.fpn = PAN([48, 96, 192], 32, len(STRIDES))
        self.head = ThinHead(32)


def load_full(path):
    model = FullView().eval()
    model.load_state_dict(torch.load(path, weights_only=True, map_location='cpu')['model'])
    return model


def positive_birds(rows):
    return [row for row in rows if any(b[0] == 5 for b in row['boxes'])]


def training_examples(train, trees, rng):
    birds = positive_birds(train)
    phases = [('wide', r) for r in rng.sample(train, 1344)]
    phases += [('small', r) for r in rng.sample(birds, 832)]
    phases += [('empty', rng.choice(trees)) for _ in range(160)]
    rng.shuffle(phases)
    for kind, row in phases:
        if kind == 'wide':
            image, boxes = full_scene(row, SIZE, rng)
        elif kind == 'small':
            field = fit_field(read_image(rng.choice(trees)), SIZE, (rng.random(), rng.random()))
            side = rng.uniform(34, 130)
            margin = side / 2 + 2
            center = (rng.uniform(margin, FIELD[0] - margin), rng.uniform(margin, FIELD[1] - margin))
            image, boxes = subject_scene(row, field, side, center, SIZE, context=rng.uniform(.2, .65))
        else:
            image = fit_field(read_image(row), SIZE, (rng.random(), rng.random()))
            boxes = []
        if rng.random() < .5:
            image = image.transpose(Image.Transpose.FLIP_LEFT_RIGHT)
            boxes = [(k, SIZE[0] - r, t, SIZE[0] - l, b) for k, l, t, r, b in boxes]
        x = np.asarray(image)[..., ::-1].copy()
        if rng.random() < .45:
            x = (x * rng.uniform(.8, 1.2) + rng.uniform(-10, 10)).clip(0, 255).astype(np.uint8)
        yield x, [(0, *b[1:]) for b in boxes if b[0] < 5]


def calibrate(train, trees, size=SIZE):
    rng = random.Random(38014)
    output = []
    for row in rng.sample(train, 32):
        picture, _ = full_scene(row)
        output.append((row['id'], bgr_from_field(picture, size)))
    for row in rng.sample(positive_birds(train), 24):
        wood = rng.choice(trees)
        picture, _ = subject_scene(row, fit_field(read_image(wood), FIELD),
                                   rng.choice((36, 44, 64, 92)), (264, 176))
        output.append((f'{row["id"]}+{wood["id"]}', bgr_from_field(picture, size)))
    return output


def train(epochs, threads, output, resume=False, initial=None):
    torch.manual_seed(26332)
    torch.set_num_threads(threads)
    torch.set_num_interop_threads(1)
    sources = records('train')
    check_split(sources, heldout_birds())
    trees = tree_rows('train')
    assert len(trees) > 16
    output.mkdir(parents=True, exist_ok=True)
    checkpoint = output / 'full-model.pt'
    if resume:
        state = torch.load(checkpoint, weights_only=True, map_location='cpu')
        model = load_full(checkpoint)
        first = state['epoch']
    else:
        model = FullView()
        if initial and initial.is_file():
            state = torch.load(initial, weights_only=True, map_location='cpu')['model']
            for i in range(len(STRIDES)):
                for field in ('weight', 'bias'):
                    name = f'head.gfl_cls.{i}.{field}'
                    value = state[name]
                    assert len(value) == len(CLASSES) + 4 * BINS
                    state[name] = torch.cat((value[:5].mean(dim=0, keepdim=True), value[len(CLASSES):]))
            model.load_state_dict(state, strict=True)
        else:
            pretrained = load(TEACHER)
            inherited = {name: value for name, value in pretrained.backbone.state_dict().items()
                         if name in model.backbone.state_dict()}
            model.backbone.load_state_dict(inherited, strict=True)
        first = 0
    model.to(memory_format=torch.channels_last)
    optimizer = torch.optim.AdamW([
        {'params': model.backbone.parameters(), 'lr': .00035},
        {'params': model.fpn.parameters(), 'lr': .0018},
        {'params': model.head.parameters(), 'lr': .0021},
    ], weight_decay=.00015)
    grid = priors('cpu', *SIZE)
    start = time.monotonic()
    history = []
    if resume and (output / 'training.json').exists():
        history = json.loads((output / 'training.json').read_text('utf-8'))
    for epoch in range(first, first + epochs):
        model.train()
        batch = []
        sums = Counter()
        for example in training_examples(sources, trees, random.Random(73500 + epoch)):
            batch.append(example)
            if len(batch) < 32:
                continue
            images, labels = zip(*batch)
            x = normalize(np.stack(images))
            boxes, supervised = target_batch(labels, ((0,) for _ in labels), 'cpu', classes=1)
            optimizer.zero_grad(set_to_none=True)
            loss = criterion(flat(model(x)), boxes, supervised, grid)
            if not torch.isfinite(loss):
                raise RuntimeError('Nonfinite full-view training loss')
            loss.backward()
            torch.nn.utils.clip_grad_norm_(model.parameters(), 9.)
            optimizer.step()
            sums['loss'] += loss.item()
            sums['batches'] += 1
            batch.clear()
        evidence = {'epoch': epoch + 1, 'loss': sums['loss'] / sums['batches'],
                    'elapsed_s': round(time.monotonic() - start, 2)}
        history.append(evidence)
        torch.save({'model': model.eval().state_dict(), 'epoch': epoch + 1}, checkpoint)
        (output / 'training.json').write_text(json.dumps(history, indent=2) + '\n', 'utf-8')
        print(evidence, flush=True)
    export(checkpoint, output=output, width=SIZE[0], height=SIZE[1],
           calibration=calibrate(sources, trees), load_model=load_full)


if __name__ == '__main__':
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument('--epochs', type=int, default=6)
    cli.add_argument('--threads', type=int, default=6)
    cli.add_argument('--output', type=Path, default=ARTIFACTS)
    cli.add_argument('--resume', action='store_true')
    cli.add_argument('--initial', type=Path, default=TRACKING / 'results/full-view-v1/full-model.pt')
    args = cli.parse_args()
    train(args.epochs, args.threads, args.output.resolve(), args.resume, args.initial)
