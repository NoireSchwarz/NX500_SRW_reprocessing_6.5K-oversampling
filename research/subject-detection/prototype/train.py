"""Fine-tune the public checkpoint; the final test split is never used here."""

import argparse
import json
import random
import time
from collections import Counter
from pathlib import Path

import numpy as np
import torch
import torch.nn.functional as F

from data import CACHE, CLASSES, sample
from model import BINS, NanoDet, decode_distribution, flat, initialize, normalize, priors


def intersection_ratio(a, b):
    inter = (torch.minimum(a[:, 2:], b[:, 2:]) - torch.maximum(a[:, :2], b[:, :2])).clamp_min(0).prod(1)
    union = (a[:, 2:]-a[:, :2]).prod(1) + (b[:, 2:]-b[:, :2]).prod(1) - inter
    cover = (torch.maximum(a[:, 2:], b[:, 2:]) - torch.minimum(a[:, :2], b[:, :2])).prod(1)
    return inter/union.clamp_min(1e-6), (cover-union)/cover.clamp_min(1e-6)


def target_batch(labels, masks, device, *, classes=len(CLASSES)):
    targets = torch.zeros((len(labels), max(1, max(map(len, labels))), 5), device=device)
    targets[..., 0] = -1
    for i, boxes in enumerate(labels):
        if boxes:
            targets[i, :len(boxes)] = torch.as_tensor(boxes, device=device)
    supervise = torch.zeros((len(labels), classes), device=device, dtype=torch.bool)
    for i, supervised_classes in enumerate(masks):
        supervise[i, supervised_classes] = True
    return targets, supervise


def criterion(predictions, annotations, supervised, grid, head_weight=1.0):
    nclasses = supervised.shape[1]
    regression = predictions[..., nclasses:].reshape(*predictions.shape[:2], 4, BINS)
    xy = grid[None, :, None, :2]
    steps = grid[None, :, None, 2]
    boxes = annotations[:, None, :, 1:]
    areas = (boxes[..., 2:] - boxes[..., :2]).prod(-1).expand(-1, len(grid), -1)
    centres = (.5*(boxes[..., :2] + boxes[..., 2:]) - xy) / steps[..., None]
    edges = torch.cat((xy - boxes[..., :2], boxes[..., 2:] - xy), dim=-1)
    extent = (boxes[..., 2:] - boxes[..., :2]).amax(-1)
    size_match = (((steps == 8) & (extent <= 72)) |
                  ((steps == 16) & (extent >= 38) & (extent <= 135)) |
                  ((steps == 32) & (extent >= 78)))
    real = annotations[:, None, :, 0] >= 0
    matches = real & (edges.min(-1).values >= 0) & (centres.abs().amax(-1) < 1.75) & size_match
    # For a tiny object between grid centres, retain its nearest stride-8 cell.
    distance = centres.square().sum(-1).masked_fill(steps != 8, float('inf'))
    closest = distance.argmin(dim=1, keepdim=True)
    fallback = torch.zeros_like(matches).scatter_(1, closest, True)
    matches |= fallback & real & ~matches.any(dim=1, keepdim=True)
    area, indices = areas.masked_fill(~matches, float('inf')).min(dim=2)
    positive = area.isfinite()
    im, point = positive.nonzero(as_tuple=True)
    obj = indices[im, point]
    gt = annotations[im, obj, 1:]
    labels = annotations[im, obj, 0].long()
    logits = predictions[..., :nclasses]
    reg = regression[im, point]
    selected_priors = grid[point]
    box_pred = decode_distribution(reg, selected_priors)
    iou, outside = intersection_ratio(box_pred, gt)
    cls_targets = torch.zeros_like(logits)
    cls_targets[im, point, labels] = iou.detach().clamp(.15, 1.)
    cls_error = F.binary_cross_entropy_with_logits(logits, cls_targets, reduction='none')
    cls_error = cls_error * (logits.sigmoid() - cls_targets).square()
    normalizer = positive.sum().clamp_min(1)
    classification = (cls_error * supervised[:, None, :]).sum()/normalizer
    corners = edges[im, point, obj]/selected_priors[:, 2:3]
    corners = corners.clamp(0, BINS-1.001)
    lo = corners.floor().long()
    frac = corners-lo
    probs = reg.log_softmax(dim=-1)
    lower = probs.gather(-1, lo.unsqueeze(-1)).squeeze(-1)
    upper = probs.gather(-1, (lo+1).unsqueeze(-1)).squeeze(-1)
    reg_weight = torch.where(labels >= 5, head_weight, 1.)
    reg_normalizer = reg_weight.sum().clamp_min(1)
    dfl = -((lower*(1-frac)+upper*frac)*reg_weight[:, None]).sum()/(4*reg_normalizer)
    giou = ((1-iou+outside)*reg_weight).sum()/reg_normalizer
    return classification + .30*dfl + 1.7*giou


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument('--epochs', type=int, default=14)
    cli.add_argument('--batch', type=int, default=32)
    cli.add_argument('--threads', type=int, default=8)
    cli.add_argument('--resume', type=Path)
    cli.add_argument('--device', default='cpu')
    args = cli.parse_args()
    torch.set_num_threads(args.threads)
    torch.set_num_interop_threads(1)
    torch.manual_seed(7158)
    rng = random.Random(8159)
    device = torch.device(args.device)
    root = Path(__file__).resolve().parent / 'results'
    root.mkdir(exist_ok=True)
    rows = json.loads((CACHE / 'records.json').read_text(encoding='utf-8'))
    train = [row for row in rows if row['split'] == 'train']
    tune = [row for row in rows if row['split'] == 'tune']
    print('train', len(train), Counter(CLASSES[b[0]] for r in train for b in r['boxes']), 'tune', len(tune), flush=True)
    model = NanoDet().to(device=device, memory_format=torch.channels_last)
    start = 0
    if args.resume:
        state = torch.load(args.resume, weights_only=True, map_location=device)
        model.load_state_dict(state['model'])
        start = state['epoch']
    else:
        print('upstream weights from epoch', initialize(model), flush=True)
    optimizer = torch.optim.AdamW([
        {'params': model.backbone.parameters(), 'lr': .00045},
        {'params': model.fpn.parameters(), 'lr': .0008},
        {'params': model.head.parameters(), 'lr': .00125},
    ], weight_decay=.0001)
    grid = priors(device)
    tune_inputs, tune_labels, tune_superview = [], [], []
    for row in tune:
        image, labels = sample(row)
        tune_inputs.append(image)
        tune_labels.append(labels)
        tune_superview.append(row['supervised'])

    for epoch in range(start, start+args.epochs):
        model.train()
        rng.shuffle(train)
        before = time.monotonic()
        losses = []
        for offset in range(0, len(train), args.batch):
            rows = train[offset:offset+args.batch]
            images, labels = zip(*(sample(row, rng=rng) for row in rows))
            x = normalize(np.stack(images)).to(device)
            tar, masks = target_batch(labels, [row['supervised'] for row in rows], device)
            optimizer.zero_grad(set_to_none=True)
            loss = criterion(flat(model(x)), tar, masks, grid)
            loss.backward()
            torch.nn.utils.clip_grad_norm_(model.parameters(), 12.)
            optimizer.step()
            losses.append(float(loss.detach()))
            if epoch == start and offset % (args.batch*32) == 0:
                print(f'epoch {epoch+1} images {offset+len(rows)}/{len(train)} '
                      f'loss {loss.item():.3f} {time.monotonic()-before:.1f}s', flush=True)
        model.eval()
        tune_loss = []
        with torch.inference_mode():
            for off in range(0, len(tune), args.batch):
                end = off+args.batch
                x = normalize(np.stack(tune_inputs[off:end])).to(device)
                tar, masks = target_batch(tune_labels[off:end], tune_superview[off:end], device)
                tune_loss.append(criterion(flat(model(x)), tar, masks, grid).item())
        record = {'epoch': epoch+1, 'train': float(np.mean(losses)), 'tune': float(np.mean(tune_loss)),
                  'seconds': time.monotonic()-before}
        print(json.dumps(record), flush=True)
        with (root / 'train.jsonl').open('a', encoding='utf-8') as out:
            out.write(json.dumps(record)+'\n')
        torch.save({'model': model.state_dict(), 'epoch': epoch+1},
                   root / f'nanodet-nx500-epoch{epoch+1:02}.pt')
        if epoch+1 in (8, 12, 17):
            for group in optimizer.param_groups:
                group['lr'] *= .55


if __name__ == '__main__':
    main()
