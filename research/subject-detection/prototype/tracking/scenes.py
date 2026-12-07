"""Generate camera-sized NV12 and training crops from the existing public split."""

import json
import random
import sys
from pathlib import Path

import numpy as np
from PIL import Image

HERE = Path(__file__).resolve().parent
PARENT = HERE.parent
sys.path.insert(0, str(PARENT))
from data import CACHE, sample

AF_W, AF_H = 528, 352
ROI_W, ROI_H = 192, 128
SIZES = ((192, 128), (128, 96))


def records(split):
    rows = json.loads((CACHE/'records.json').read_text(encoding='utf-8'))
    return [r for r in rows if r['split'] == split]


def animal(row):
    return next((b for b in row['boxes'] if b[0] >= 5), None)


def scaled_scene(row, head_side):
    with Image.open(CACHE/row['path']) as raw:
        content = raw.convert('RGB')
    cls, x, y, r, b = animal(row)
    w, h = content.size
    scale = min(AF_W/w, AF_H/h, head_side/max(w*(r-x), h*(b-y)))
    w, h = max(2, round(w*scale)), max(2, round(h*scale))
    content = content.resize((w,h), Image.Resampling.LANCZOS)
    labels = [(label, l*w, t*h, r*w, b*h) for label,l,t,r,b in row['boxes']]
    head = next(box for box in labels if box[0] == cls)
    return content, labels, ((head[1]+head[3])/2, (head[2]+head[4])/2)


def paste(scene, size, center, background, visible=True):
    image, source, anchor = scene
    x, y = (round(target-ref) for target,ref in zip(center,anchor))
    canvas = Image.new('RGB', size, background)
    if not visible:
        return canvas, []
    canvas.paste(image, (x,y))
    boxes = [(label,l+x,t+y,r+x,b+y) for label,l,t,r,b in source]
    return canvas, boxes


def clipped(boxes, width, height, origin=(0,0)):
    ox,oy = origin
    result = []
    for label, l,t,r,b in boxes:
        x,y,u,v = max(0,l-ox),max(0,t-oy),min(width,r-ox),min(height,b-oy)
        if u-x < 2 or v-y < 2:
            continue
        covered = (u-x)*(v-y)/((r-l)*(b-t))
        if covered < (.72 if label>=5 else .3):
            continue
        result.append((label, x,y,u,v))
    return result


def training_crop(row, rng, size, augment):
    w,h = size
    if animal(row) is None or (augment and rng.random() < .18):
        base, boxes = sample(row, rng=rng if augment else None)
        bw,bh = base.shape[1],base.shape[0]
        image = Image.fromarray(base[...,::-1]).resize(size, Image.Resampling.BILINEAR)
        return np.asarray(image)[...,::-1].copy(), [
            (label, l*w/bw,t*h/bh,r*w/bw,b*h/bh) for label,l,t,r,b in boxes]
    # New views include 18–36px heads and larger heads for continuation after acquisition.
    side = rng.uniform(18,40) if rng.random() < .82 else rng.uniform(40,66)
    scene = scaled_scene(row, side)
    center = (rng.uniform(28,ROI_W-28), rng.uniform(24,ROI_H-24))
    tint = rng.randint(77,151)
    patch, visible = paste(scene,(ROI_W,ROI_H),center,(tint,tint,tint))
    targets = clipped(visible, ROI_W,ROI_H)
    image = np.asarray(patch.resize(size,Image.Resampling.BILINEAR))[...,::-1].copy()
    targets = [(label,l*w/ROI_W,t*h/ROI_H,r*w/ROI_W,b*h/ROI_H) for label,l,t,r,b in targets]
    if augment:
        if rng.random() < .5:
            image = image[:,::-1].copy()
            targets = [(label,w-r,t,w-l,b) for label,l,t,r,b in targets]
        slope,bias = rng.uniform(.83,1.16),rng.uniform(-13,13)
        image = np.clip(image*slope+bias,0,255).astype(np.uint8)
    return image, targets


def calibration(rows, size):
    rng = random.Random(627512)
    animals = [r for r in rows if animal(r) is not None]
    others = [r for r in rows if animal(r) is None]
    chosen = rng.sample(animals,48)+rng.sample(others,12)
    return [(r['id'],training_crop(r,rng,size,False)[0]) for r in chosen]


def nv12(image):
    r,g,b = np.asarray(image,dtype=np.int32).transpose(2,0,1)
    y = 16+((66*r+129*g+25*b+128)>>8)
    u = 128+((-38*r-74*g+112*b+128)>>8)
    v = 128+((112*r-94*g-18*b+128)>>8)
    h,w=y.shape
    u = (u.reshape(h//2,2,w//2,2).sum((1,3))+2)>>2
    v = (v.reshape(h//2,2,w//2,2).sum((1,3))+2)>>2
    uv = np.stack((u,v),axis=-1)
    return np.concatenate((y.astype(np.uint8).ravel(),uv.astype(np.uint8).ravel()))
