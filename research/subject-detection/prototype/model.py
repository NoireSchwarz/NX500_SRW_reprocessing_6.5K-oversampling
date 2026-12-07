"""NanoDet-m-0.5x backbone, PAN and GFL inference head for the eight labels."""

from pathlib import Path
import sys
from types import ModuleType

import torch
from torch import nn

from data import CACHE, CLASSES, HEIGHT, NANODET_REVISION, WIDTH

UPSTREAM = CACHE / 'upstream' / f'nanodet-{NANODET_REVISION}' / 'nanodet'
STRIDES = (8, 16, 32)
BINS = 8
BGR_MEAN = (103.53, 116.28, 123.675)
BGR_STD = (57.375, 57.12, 58.395)

# Import the upstream operators without initializing its training/UI packages.
for part in ('', 'model', 'model.backbone', 'model.fpn', 'model.module'):
    name = 'nanodet' + ('.' + part if part else '')
    package = ModuleType(name)
    package.__path__ = [str(UPSTREAM.joinpath(*part.split('.')))]
    sys.modules[name] = package

from nanodet.model.backbone.shufflenetv2 import ShuffleNetV2
from nanodet.model.fpn.pan import PAN
from nanodet.model.module.conv import DepthwiseConvModule


class Head(nn.Module):
    def __init__(self):
        super().__init__()
        self.cls_convs = nn.ModuleList([
            nn.Sequential(*(DepthwiseConvModule(96, 96, 3, padding=1, activation='LeakyReLU')
                            for _ in range(2))) for _ in STRIDES
        ])
        self.gfl_cls = nn.ModuleList([nn.Conv2d(96, len(CLASSES)+4*BINS, 1) for _ in STRIDES])

    def forward(self, xs):
        return tuple(out(block(x)) for x, block, out in zip(xs, self.cls_convs, self.gfl_cls))


class NanoDet(nn.Module):
    def __init__(self):
        super().__init__()
        self.backbone = ShuffleNetV2(model_size='0.5x', activation='LeakyReLU', pretrain=False)
        self.fpn = PAN([48, 96, 192], 96, 3)
        self.head = Head()

    def forward(self, x):
        return self.head(self.fpn(self.backbone(x)))


def initialize(model):
    # The only external pickle class is dead Lightning callback metadata.
    class ModelCheckpoint:
        pass

    allowed = [(ModelCheckpoint, 'pytorch_lightning.callbacks.model_checkpoint.ModelCheckpoint')]
    with torch.serialization.safe_globals(allowed):
        original = torch.load(CACHE / 'nanodet_m_0.5x.ckpt', weights_only=True, map_location='cpu')
    source = {k.removeprefix('model.'): v for k, v in original['state_dict'].items()}
    for key in list(source):
        if key.startswith(('head.gfl_reg.', 'head.distribution_project.')):
            del source[key]
    for i in range(3):
        prefix = f'head.gfl_cls.{i}.'
        weight, bias = source[prefix+'weight'], source[prefix+'bias']
        new_weight = torch.zeros((len(CLASSES)+4*BINS, *weight.shape[1:]))
        new_bias = torch.full((len(CLASSES)+4*BINS,), -4.6)
        # COCO class order: person, car=2, bird=14, cat=15, dog=16.
        new_weight[1:5] = weight[[14, 16, 15, 2]]
        new_bias[1:5] = bias[[14, 16, 15, 2]]
        new_weight[len(CLASSES):], new_bias[len(CLASSES):] = weight[80:], bias[80:]
        source[prefix+'weight'], source[prefix+'bias'] = new_weight, new_bias
    model.load_state_dict(source, strict=True)
    return original['epoch']


def normalize(bgr):
    x = torch.as_tensor(bgr).permute(0, 3, 1, 2).contiguous(memory_format=torch.channels_last)
    x = x.float()
    return (x - x.new_tensor(BGR_MEAN)[None, :, None, None]) / x.new_tensor(BGR_STD)[None, :, None, None]


def flat(outputs):
    return torch.cat([x.flatten(2) for x in outputs], dim=2).permute(0, 2, 1)


def priors(device, width=WIDTH, height=HEIGHT):
    result = []
    for step in STRIDES:
        y, x = torch.meshgrid(torch.arange(height//step, device=device),
                              torch.arange(width//step, device=device), indexing='ij')
        x, y = (x + .5) * step, (y + .5) * step
        result.append(torch.stack((x, y, torch.full_like(x, step)), dim=-1).reshape(-1, 3))
    return torch.cat(result)


def decode_distribution(regression, grid):
    distances = (regression.softmax(-1) * torch.arange(BINS, device=regression.device)).sum(-1)
    xy = grid[..., :2]
    distances = distances * grid[..., 2:3]
    return torch.cat((xy-distances[..., :2], xy+distances[..., 2:]), dim=-1)


def load(path):
    model = NanoDet().eval()
    model.load_state_dict(torch.load(Path(path), weights_only=True, map_location='cpu')['model'])
    return model
