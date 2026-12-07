"""Evaluate INT8 and FP32 at tuning-only thresholds, including actual AF selections."""

import argparse
from collections import Counter, defaultdict
import ctypes as C
import json
import sys
from pathlib import Path
import struct
import time

import numpy as np
from PIL import Image
import torch
from torchvision.ops import batched_nms

from data import AF_HEIGHT, AF_WIDTH, CACHE, CLASSES, HEIGHT, WIDTH, sample
from model import BINS, decode_distribution, flat, load, normalize, priors

ROOT = Path(__file__).resolve().parent
RESULTS = ROOT / 'results'
RAW_COUNT = (WIDTH*HEIGHT//64 + WIDTH*HEIGHT//256 + WIDTH*HEIGHT//1024)*(len(CLASSES)+4*BINS)
THRESHOLDS = (.045, .06, .08, .1, .12, .15, .18, .22, .26, .30, .35, .40, .45)


class Detection(C.Structure):
    _fields_ = [(key, C.c_float) for key in ('x', 'y', 'r', 'b', 'score')] + [('label', C.c_int)]


class FocusBox(C.Structure):
    _fields_ = [(key, C.c_int) for key in ('x', 'y', 'w', 'h', 'label', 'head')]


class Int8:
    def __init__(self):
        suffix = 'dll' if sys.platform == 'win32' else 'dylib' if sys.platform == 'darwin' else 'so'
        self.lib = C.CDLL(str(RESULTS / f'nanodet-host.{suffix}'))
        self.lib.nx_alloc.restype = C.c_void_p
        self.lib.nx_free.argtypes = [C.c_void_p]
        self.lib.nx_bgr.argtypes = self.lib.nx_nv12.argtypes = [C.c_void_p, C.c_void_p, C.c_void_p]
        self.lib.nx_objects.argtypes = [C.c_void_p, C.c_void_p, C.POINTER(C.c_float), C.POINTER(Detection)]
        self.lib.nx_objects.restype = C.c_int
        self.lib.nx_plan.argtypes = [C.POINTER(Detection), C.c_int]
        self.lib.nx_plan.restype = FocusBox
        self.space = self.lib.nx_alloc()
        if not self.space:
            raise MemoryError('Unable to allocate INT8 context')

    def run(self, image, thresholds, native=False):
        packed = np.ascontiguousarray(image, dtype=np.uint8)
        output = np.empty(RAW_COUNT, dtype=np.int8)
        start = time.perf_counter_ns()
        start_core = self.lib.nx_nv12 if native else self.lib.nx_bgr
        start_core(self.space, packed.ctypes.data, output.ctypes.data)
        found = self.objects(output, thresholds)
        return found, output, time.perf_counter_ns()-start

    def objects(self, output, thresholds):
        found = (Detection*64)()
        count = self.lib.nx_objects(self.space, output.ctypes.data, (C.c_float*8)(*thresholds), found)
        return [(p.label, p.x, p.y, p.r, p.b, p.score) for p in found[:count]]

    def plan(self, detections):
        boxes = (Detection*len(detections))(*(Detection(*p[1:], p[0]) for p in detections))
        return self.lib.nx_plan(boxes, len(detections))

    def close(self):
        self.lib.nx_free(self.space)


def iou(a, b):
    l1, t1, r1, b1 = a[1:5]
    l2, t2, r2, b2 = b[1:5]
    inter = max(0., min(r1,r2)-max(l1,l2))*max(0., min(b1,b2)-max(t1,t2))
    return inter/max(1e-9, (r1-l1)*(b1-t1)+(r2-l2)*(b2-t2)-inter)


def centre_in(pred, gt):
    x, y = (pred[1]+pred[3])*.5, (pred[2]+pred[4])*.5
    return gt[1] <= x <= gt[3] and gt[2] <= y <= gt[4]


def counts(pairs, thresholds):
    stats = [Counter() for _ in CLASSES]
    for labels, detections, known in pairs:
        left = list(labels)
        for gt in left:
            stats[gt[0]]['gt'] += 1
        for p in sorted(detections, key=lambda d: -d[5]):
            cls = p[0]
            if cls not in known or p[5] < thresholds[cls]:
                continue
            matches = [(iou(gt,p), k) for k,gt in enumerate(left) if gt[0] == cls]
            score, index = max(matches, default=(0., -1))
            if score >= .5:
                stats[cls]['tp'] += 1
                del left[index]
            else:
                stats[cls]['fp'] += 1
    return stats


def read_floats(model, images, thresholds):
    grid = priors('cpu')
    with torch.inference_mode():
        predictions = flat(model(normalize(np.stack(images))))
        scores = predictions[..., :8].sigmoid()
        boxes = decode_distribution(predictions[..., 8:].reshape(len(images), -1, 4, 8), grid)
        boxes[..., 0::2].clamp_(0, WIDTH)
        boxes[..., 1::2].clamp_(0, HEIGHT)
        result = []
        for xy, s in zip(boxes, scores):
            point, cls = (s >= torch.as_tensor(thresholds)[None]).nonzero(as_tuple=True)
            confidence = s[point, cls]
            order = confidence.argsort(descending=True, stable=True)[:128]
            candidate, scores_i, label = xy[point[order]], confidence[order], cls[order]
            selected = batched_nms(candidate, scores_i, label, .6)[:64]
            result.append([(int(label[k]), *candidate[k].tolist(), float(scores_i[k])) for k in selected])
        return result


def to_native_nv12(bgr):
    image = Image.fromarray(np.ascontiguousarray(bgr[..., ::-1])).resize((AF_WIDTH, AF_HEIGHT), Image.Resampling.BILINEAR)
    r,g,b = np.asarray(image, dtype=np.int32).transpose(2,0,1)
    y = 16 + ((66*r+129*g+25*b+128)>>8)
    u = 128 + ((-38*r-74*g+112*b+128)>>8)
    v = 128 + ((112*r-94*g-18*b+128)>>8)
    u = ((u.reshape(AF_HEIGHT//2,2,AF_WIDTH//2,2).sum((1,3))+2)>>2)
    v = ((v.reshape(AF_HEIGHT//2,2,AF_WIDTH//2,2).sum((1,3))+2)>>2)
    uv = np.stack((u,v), axis=-1)
    return y.astype(np.uint8).tobytes()+uv.astype(np.uint8).tobytes()


def from_native_nv12(raw):
    data = np.frombuffer(raw, dtype=np.uint8)
    sy = (np.arange(HEIGHT)*2+1)*AF_HEIGHT//(2*HEIGHT)
    sx = (np.arange(WIDTH)*2+1)*AF_WIDTH//(2*WIDTH)
    y = (data[:AF_HEIGHT*AF_WIDTH].reshape(AF_HEIGHT,AF_WIDTH)[np.ix_(sy,sx)].astype(np.int32)-16).clip(0)*298
    uv = data[AF_HEIGHT*AF_WIDTH:].reshape(AF_HEIGHT//2,AF_WIDTH//2,2)[np.ix_(sy//2,sx//2)].astype(np.int32)-128
    u,v = uv.transpose(2,0,1)
    return np.clip(np.stack((y+516*u+128,y-100*u-208*v+128,y+409*v+128), axis=-1)>>8, 0, 255).astype(np.uint8)


def fnv(raw):
    value = 2_166_136_261
    for v in raw:
        value = ((value^v)*16_777_619) & 0xffffffff
    return f'{value:08x}'


def make_arm_fixtures(rows, backend, thresholds):
    old = ROOT.parent / 'nx500-040-eye-cnn-work/yunet-speed1/card/nxl-eye-speed-yunet1/inputs.bin'
    payload = old.read_bytes()
    expected = 20+AF_WIDTH*AF_HEIGHT*3//2
    count, w, h = struct.unpack_from('<III', payload, 8)
    assert (count,w,h) == (8,AF_WIDTH,AF_HEIGHT)
    frames, fixtures = [], []
    for i in range(8):
        offset = 20+i*expected
        frames.append((f'eye-benchmark-{i}', payload[offset:offset+20], payload[offset+20:offset+expected]))
    for label in (1,2,3,4):
        subset = [row for row in rows if any(b[0] == label for b in row['boxes'])
                  and (label == 4 or any(b[0] == label+4 for b in row['boxes']))]
        for row in subset[:2]:
            frames.append((row['id'], bytes(20), to_native_nv12(sample(row)[0])))
    assert len(frames) == 16
    native_size = AF_WIDTH*AF_HEIGHT*3//2
    with (RESULTS / 'frames.bin').open('wb') as stream:
        for name, face, nv12 in frames:
            assert len(nv12) == native_size
            stream.write(face+nv12)
            output, raw, _ = backend.run(np.frombuffer(nv12, dtype=np.uint8), thresholds, native=True)
            _, from_bgr, _ = backend.run(from_native_nv12(nv12), thresholds)
            np.testing.assert_array_equal(from_bgr, raw)
            box = backend.plan(output)
            fixtures.append({'id': name, 'hash': fnv(raw.tobytes()), 'boxes': len(output),
                             'focus': [getattr(box, key) for key, _ in box._fields_]})
    (RESULTS / 'arm-fixtures.json').write_text(json.dumps(fixtures, indent=2), encoding='utf-8')
    (RESULTS / 'scores.bin').write_bytes(struct.pack('<8f', *thresholds))


def head_metrics(table, labels, detections, proposal):
    native_sx, native_sy = AF_WIDTH/WIDTH, AF_HEIGHT/HEIGHT
    if proposal.label >= 0:
        assert (18 <= proposal.w <= AF_WIDTH and 18 <= proposal.h <= AF_HEIGHT and
                0 <= proposal.x <= AF_WIDTH-proposal.w and 0 <= proposal.y <= AF_HEIGHT-proposal.h)
    for gt in labels:
        if gt[0] < 5:
            continue
        length = max((gt[3]-gt[1])*native_sx, (gt[4]-gt[2])*native_sy)
        bucket = '<18' if length < 18 else '18-36' if length <= 36.5 else '36-72' if length <= 72 else '>72'
        same = [p for p in detections if p[0] == gt[0]]
        hit = any(iou(p,gt) >= .5 for p in same)
        centre = any(centre_in(p,gt) and iou(p,gt) >= .15 for p in same)
        x,y = (proposal.x+proposal.w*.5)/native_sx,(proposal.y+proposal.h*.5)/native_sy
        af_hit = proposal.head and proposal.label+4 == gt[0] and gt[1] <= x <= gt[3] and gt[2] <= y <= gt[4]
        stat = table[CLASSES[gt[0]]][bucket]
        stat['gt'] += 1
        stat['iou50'] += int(hit)
        stat['center_and_iou15'] += int(centre)
        stat['af_head_center'] += int(af_hit)


def small_threshold_sweep(rows, int8, base):
    # This diagnostic uses the same held-out stress transforms and never changes model thresholds.
    selected = [r for r in rows if any(b[0] >= 5 for b in r['boxes'])]
    cutoffs = (.45, .30, .20, .10)
    states = {str(th): {'head': defaultdict(lambda: defaultdict(Counter)), 'pairs': []} for th in cutoffs}
    for i, r in enumerate(selected):
        image, gt = sample(r, stress=(23,29,35)[i%3])
        native = np.frombuffer(to_native_nv12(image), dtype=np.uint8)
        _, raw, _ = int8.run(native, base, native=True)
        for cutoff in cutoffs:
            # Keep the chosen body thresholds to separate head confidence from body loss.
            thresholds = base[:5]+[cutoff]*3
            proposals = int8.objects(raw, thresholds)
            state = states[str(cutoff)]
            head_metrics(state['head'], gt, proposals, int8.plan(proposals))
            state['pairs'].append((gt, proposals, r['supervised']))
    results = {}
    for cutoff, state in states.items():
        head = [stat for sizes in state['head'].values() for stat in sizes.values()]
        metrics = {key: sum(x[key] for x in head) for key in ('gt','iou50','center_and_iou15','af_head_center')}
        scored = counts(state['pairs'], base[:5]+[float(cutoff)]*3)
        metrics['head_false_positives_iou50'] = sum(x['fp'] for x in scored[5:])
        results[cutoff] = metrics
    (RESULTS/'small-threshold-sweep.json').write_text(json.dumps(results,indent=2), encoding='utf-8')
    print('stress head threshold diagnostic', results, flush=True)


def verify_focus_policy(int8):
    edge_case = [(1, 0, 0, 10, 12, .9), (5, .4, .2, 3, 2, .8), (5, 13, 10, 16, 12, .99)]
    large = [(2, 35, 25, 130, 100, .88), (6, 48, 32, 73, 56, .75)]
    wrong = [(3, 50, 45, 150, 102, .89), (6, 52, 50, 62, 55, .99)]
    a, b, c = (int8.plan(x) for x in (edge_case, large, wrong))
    assert (a.x, a.y, a.w, a.h, a.label, a.head) == (0,0,18,18,1,1)
    assert (b.w,b.h,b.head,b.label) == (69,66,1,2)
    assert c.label == 3 and c.head == 0 and c.w > 18


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument('checkpoint', type=Path)
    cli.add_argument('--sweep-only', action='store_true')
    args = cli.parse_args()
    torch.set_num_threads(5)
    torch.set_num_interop_threads(1)
    rows = json.loads((CACHE/'records.json').read_text(encoding='utf-8'))
    tune = [r for r in rows if r['split'] == 'tune']
    test = [r for r in rows if r['split'] == 'test']
    int8 = Int8()
    verify_focus_policy(int8)
    if args.sweep_only:
        saved = json.loads((RESULTS/'accuracy.json').read_text(encoding='utf-8'))
        small_threshold_sweep(test, int8, [saved['thresholds'][k] for k in CLASSES])
        int8.close()
        return
    model = load(args.checkpoint)
    pairs = []
    start = time.monotonic()
    for item in tune:
        x, labels = sample(item)
        native = np.frombuffer(to_native_nv12(x), dtype=np.uint8)
        detections, _, _ = int8.run(native, [.035]*8, native=True)
        pairs.append((labels, detections, item['supervised']))
    selected = [-1.]*len(CLASSES)
    weights = [.12]*len(CLASSES)
    for threshold in THRESHOLDS:
        for i, values in enumerate(counts(pairs, [threshold]*8)):
            f1 = 2*values['tp']/max(1, values['gt']+values['tp']+values['fp'])
            if f1 > selected[i]:
                selected[i], weights[i] = f1, threshold
    print('tuning templates', len(tune), 'thresholds', weights, 'F1', selected,
          'elapsed', time.monotonic()-start, flush=True)
    make_arm_fixtures(test, int8, weights)
    result = {'tuning_count': len(tune), 'test_count': len(test), 'thresholds': dict(zip(CLASSES, weights)),
              'tuning_iou50_f1': dict(zip(CLASSES, selected)), 'scenario': {}}
    for scenario in ('heldout', 'small_stress'):
        pool = test if scenario == 'heldout' else [r for r in test if any(b[0] >= 5 for b in r['boxes'])]
        stats = {mode: defaultdict(lambda: defaultdict(Counter)) for mode in ('int8', 'fp32')}
        mode_pairs = {'int8': [], 'fp32': []}
        host_latencies = []
        for off in range(0, len(pool), 24):
            batch = pool[off:off+24]
            images, labels = zip(*(sample(row, stress=None if scenario == 'heldout' else (23, 29, 35)[(off+i) % 3])
                                   for i,row in enumerate(batch)))
            native = [to_native_nv12(image) for image in images]
            float_result = read_floats(model, [from_native_nv12(x) for x in native], weights)
            for row, gt, frame, fp32 in zip(batch, labels, native, float_result):
                int_predictions, _, elapsed = int8.run(np.frombuffer(frame, dtype=np.uint8), weights, native=True)
                host_latencies.append(elapsed)
                for name, detections in (('int8',int_predictions), ('fp32',fp32)):
                    mode_pairs[name].append((gt, detections, row['supervised']))
                    head_metrics(stats[name], gt, detections, int8.plan(detections))
            if off % 240 == 0:
                print(scenario, min(off+24,len(pool)), '/', len(pool), flush=True)
        result['scenario'][scenario] = {
            'image_count': len(pool),
            'head_by_size': stats,
            'detection_iou50': {mode: dict(zip(CLASSES, counts(v, weights))) for mode,v in mode_pairs.items()},
            'x86_int8_native_input_and_decode_ms': dict(zip(('p50','p95'), np.percentile(host_latencies, [50,95])/1e6))
        }
    (RESULTS/'accuracy.json').write_text(json.dumps(result, indent=2), encoding='utf-8')
    print('accuracy saved', time.monotonic()-start, flush=True)
    int8.close()


if __name__ == '__main__':
    main()
