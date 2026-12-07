"""Fold BN and calibrate a static signed INT8 graph for the Cortex-A9 runner."""

import argparse
import json
import math
import random
from pathlib import Path

import numpy as np
import torch
import torch.nn.functional as F
from torch import nn

from data import CACHE, HEIGHT, WIDTH, sample
from model import BGR_MEAN, BGR_STD, BINS, load, normalize

ROOT = Path(__file__).resolve().parent
RESULTS = ROOT / 'results'
QCONV = 1 << 31
QMERGE = 1 << 16


class Graph:
    def __init__(self, model, inputs):
        self.values = [inputs]
        self.ops = []
        x = self.sequential(model.backbone.conv1, 0)
        x = self.node('POOL', x, F.max_pool2d(self.values[x], 3, 2, 1))
        levels = []
        for stage in (model.backbone.stage2, model.backbone.stage3, model.backbone.stage4):
            for block in stage:
                if block.stride == 1:
                    a, b = self.values[x].chunk(2, dim=1)
                    a = self.node('SLICE', x, a, offset=0)
                    b = self.node('SLICE', x, b, offset=self.values[a].shape[1])
                else:
                    a, b = self.sequential(block.branch1, x), x
                b = self.sequential(block.branch2, b)
                v = torch.stack((self.values[a], self.values[b]), dim=2).flatten(1, 2)
                x = self.node('SHUFFLE', a, v, b=b)
            levels.append(x)
        for i, layer in enumerate(model.fpn.lateral_convs):
            levels[i] = self.sequential(list(layer.children()), levels[i])
        for i in (2, 1):
            levels[i-1] = self.merge(levels[i-1], levels[i], 2)
        for i in (0, 1):
            levels[i+1] = self.merge(levels[i+1], levels[i], .5)
        self.outputs = []
        for i, x in enumerate(levels):
            for unit in model.head.cls_convs[i]:
                x = self.sequential([unit.depthwise, unit.dwnorm, unit.act,
                                     unit.pointwise, unit.pwnorm, unit.act], x)
            self.outputs.append(self.sequential([model.head.gfl_cls[i]], x))

    def node(self, kind, a, value, **kwargs):
        self.ops.append(dict(kind=kind, a=a, d=len(self.values), **kwargs))
        self.values.append(value.contiguous())
        return len(self.values)-1

    def merge(self, a, b, rate):
        value = self.values[a] + F.interpolate(self.values[b], scale_factor=rate, mode='bilinear',
                                              align_corners=False)
        return self.node('UP' if rate == 2 else 'DOWN', a, value, b=b)

    def sequential(self, units, x):
        items = list(units)
        index = 0
        while index < len(items):
            layer = items[index]
            assert isinstance(layer, nn.Conv2d), layer
            index += 1
            weights = layer.weight.detach()
            bias = layer.bias.detach() if layer.bias is not None else torch.zeros(layer.out_channels)
            if index < len(items) and isinstance(items[index], nn.BatchNorm2d):
                bn = items[index]
                scale = bn.weight / (bn.running_var + bn.eps).sqrt()
                weights = weights * scale[:, None, None, None]
                bias = bn.bias + (bias-bn.running_mean)*scale
                index += 1
            ls = 1.0
            if index < len(items) and isinstance(items[index], (nn.LeakyReLU, nn.ReLU)):
                act = items[index]
                ls = act.negative_slope if isinstance(act, nn.LeakyReLU) else 0.0
                index += 1
            out = F.conv2d(self.values[x], weights, bias, layer.stride, layer.padding, groups=layer.groups)
            if ls != 1.0:
                out = F.leaky_relu(out, ls)
            x = self.node('DEPTH' if layer.groups != 1 else 'CONV', x, out,
                          weight=weights.numpy(), bias=bias.numpy(), slope=ls, step=layer.stride[0],
                          pad=layer.padding[0], kernel=layer.kernel_size[0])
        return x


def allocate(graph):
    sizes = [math.prod(x.shape[1:]) for x in graph.values]
    last = list(range(len(sizes)))
    for op in graph.ops:
        for k in ('a', 'b'):
            if k in op:
                last[op[k]] = op['d']
    for result in graph.outputs:
        last[result] = len(sizes)
    offsets = []
    active = []
    arena = 0
    for i, size in enumerate(sizes):
        active = [(lo, hi, live) for lo, hi, live in active if live >= i]
        left = 0
        for lo, hi, _ in sorted(active):
            if left+size <= lo:
                break
            left = (hi+15) & ~15
        offsets.append(left)
        active.append((left, left+size, last[i]))
        arena = max(arena, left+size)
    return offsets, arena


def scale_of(value):
    values = value.numpy().reshape(-1)
    return max(.000015, float(np.quantile(np.abs(values[::5]), .99985))/127)


def array(out, kind, symbol, values):
    values = np.asarray(values).ravel()
    out.write(f'static const {kind} {symbol}[] = {{\n')
    for k in range(0, len(values), 22):
        out.write('    ' + ', '.join(map(str, values[k:k+22])) + ',\n')
    out.write('};\n')


def export(path, *, output=RESULTS, width=WIDTH, height=HEIGHT, calibration=None, load_model=load):
    torch.set_num_threads(5)
    if torch.get_num_interop_threads()!=1:
        torch.set_num_interop_threads(1)
    model = load_model(path).to(memory_format=torch.channels_last)
    if calibration is None:
        rows = json.loads((CACHE / 'records.json').read_text(encoding='utf-8'))
        train = [r for r in rows if r['split'] == 'train']
        selected = random.Random(7147).sample(train, 60)
        calibration = [(r['id'], sample(r)[0]) for r in selected]
    batch = normalize(np.stack([frame for _, frame in calibration]))
    assert tuple(batch.shape[-2:]) == (height, width)
    with torch.inference_mode():
        graph = Graph(model, batch)
        reference = model(batch[:6])
        classes = reference[0].shape[1] - 4 * BINS
        assert classes > 0 and all(out.shape[1] == classes + 4 * BINS for out in reference)
        for k, ref in zip(graph.outputs, reference):
            torch.testing.assert_close(graph.values[k][:6], ref, rtol=.001, atol=.00012)
    scales = [scale_of(value) for value in graph.values]
    # Input range follows the full 8-bit image domain, even if calibration lacks white or black.
    scales[0] = max(max(abs((byte-m)/s) for byte in (0, 255))
                    for m, s in zip(BGR_MEAN, BGR_STD))/127
    for op in graph.ops:
        if op['kind'] == 'SLICE':
            scales[op['d']] = scales[op['a']]
    offsets, arena = allocate(graph)
    convolution_macs = 0
    counts = {}
    output_count = sum(math.prod(graph.values[i].shape[1:]) for i in graph.outputs)
    output.mkdir(parents=True, exist_ok=True)
    with (output / 'int8_model.h').open('w', encoding='ascii') as out:
        print(f'enum {{ MODEL_W={width}, MODEL_H={height}, ARENA_BYTES={arena}, '
              f'RAW_COUNT={output_count}, CLASSES={classes} }};', file=out)
        print('static const struct tensor shapes[] = {', file=out)
        for value, offset in zip(graph.values, offsets):
            _, c, h, w = value.shape
            print(f'    {{{w}, {h}, {c}, {offset}}},', file=out)
        print('};', file=out)
        array(out, 'int', 'results_nodes', graph.outputs)
        array(out, 'float', 'result_scale', [f'{scales[i]:.10g}f' for i in graph.outputs])
        quant_input = [(np.arange(256) - mean)/std/scales[0] for mean, std in zip(BGR_MEAN, BGR_STD)]
        array(out, 'int8_t', 'bgr_input_lut', np.clip(np.round(quant_input), -127, 127).astype(np.int8))
        operations = []
        for op in graph.ops:
            a, b, d = op['a'], op.get('b', 0), op['d']
            kind = op['kind']
            counts[kind] = counts.get(kind, 0) + 1
            src, dst = scales[a], scales[d]
            descriptor = f'{kind}, {a}, {b}, {d}, '
            multiplier = [round(QMERGE*src/dst), round(QMERGE*scales[b]/dst)]
            if kind in ('DEPTH', 'CONV'):
                weight = op['weight']
                co, ci, kh, kw = weight.shape
                wscale = np.maximum(1e-8, np.abs(weight).reshape(co, -1).max(axis=1)/127)
                quant = np.clip(np.rint(weight/wscale[:, None, None, None]), -127, 127).astype(np.int8)
                b_quant = np.rint(op['bias']/(src*wscale)).astype(np.int32)
                if kind == 'CONV':
                    prepared = quant.transpose(0, 2, 3, 1).reshape(co, -1)
                    length = (prepared.shape[1]+15)&~15
                    prepared = np.pad(prepared, ((0, 0), (0, length-prepared.shape[1])))
                else:
                    prepared = quant.transpose(2, 3, 1, 0).reshape(-1, co)
                    length = 0
                gain = src*wscale/dst
                assert gain.max() < 1., (d, gain.max())
                assert (np.abs(b_quant.astype(np.int64)) + ci*kw*kh*127**2).max() < 2**31
                context = f'n{d}'
                array(out, 'int8_t', context+'_w', prepared)
                array(out, 'int32_t', context+'_b', b_quant)
                array(out, 'int32_t', context+'_g', np.round(gain*QCONV).astype(np.int32))
                array(out, 'int32_t', context+'_n', np.round(op['slope']*gain*QCONV).astype(np.int32))
                print(f'static const struct conv {context} = '
                      f'{{{context}_w, {context}_b, {context}_g, {context}_n, '
                      f'{op["step"]}, {op["kernel"]}, {op["pad"]}, {length}}};', file=out)
                descriptor += f'&{context}, '
                convolution_macs += math.prod(graph.values[d].shape[1:])*ci*kh*kw
            else:
                descriptor += '0, '
            descriptor += f'{op.get("offset", 0)}, ' + ', '.join(map(str, multiplier))
            operations.append('    {'+descriptor+'},')
        print('static const struct op operations[] = {', *operations, '};', sep='\n', file=out)
    info = {'checkpoint': path.name, 'input_hwc': [height, width, 3], 'native_af_size': [528, 352],
            'calibration_train_ids': [name for name, _ in calibration], 'arena_bytes': arena,
            'convolution_macs': convolution_macs, 'graph_operations': counts,
            'output_nodes': graph.outputs, 'output_scales': [scales[i] for i in graph.outputs],
            'raw_count': output_count, 'score_outputs': classes, 'fused_fp32_parity': 'checked against upstream ops'}
    (output / 'int8_graph.json').write_text(json.dumps(info, indent=2), encoding='utf-8')
    print({k: v for k, v in info.items() if k != 'calibration_train_ids'}, flush=True)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('checkpoint', type=Path)
    export(parser.parse_args().checkpoint)
