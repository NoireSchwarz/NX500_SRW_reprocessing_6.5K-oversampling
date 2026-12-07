"""Fine-tune one NanoDet checkpoint on both input shapes, using crop-specific labels."""

import argparse
import json
import random
import time

import numpy as np
import torch

from scenes import HERE, PARENT, SIZES, records, training_crop
from model import BINS, decode_distribution, flat, load, normalize, priors
from train import criterion, target_batch


def split_item(row,size,rng,augment):
    im, boxes = training_crop(row,rng,size,augment)
    return im, boxes, row['supervised']


def score(model, input_cache):
    # Tuning uses only the original separate tuning split and checks localization of small heads.
    total, found = 0, 0
    with torch.inference_mode():
        for size, items in input_cache.items():
            grid = priors('cpu',*size)
            for offset in range(0,len(items),32):
                images, truth, _ = zip(*items[offset:offset+32])
                out = flat(model(normalize(np.stack(images))))
                cls = out[..., :8].sigmoid()
                boxes = decode_distribution(out[...,8:].reshape(len(images),-1,4,BINS),grid)
                boxes[...,0::2].clamp_(0,size[0])
                boxes[...,1::2].clamp_(0,size[1])
                for j, labels in enumerate(truth):
                    for label,l,t,r,b in labels:
                        if label < 5:
                            continue
                        cand=boxes[j][cls[j,:,label] >= .29]
                        gt=cand.new_tensor([l,t,r,b])
                        area=(cand[:,2:]-cand[:,:2]).prod(1)
                        overlap=(torch.minimum(cand[:,2:],gt[2:])-torch.maximum(cand[:,:2],gt[:2])).clamp_min(0).prod(1)
                        iou=overlap/(area+(r-l)*(b-t)-overlap).clamp_min(1e-5)
                        total += 1
                        found += int((iou>=.5).any())
    return found, total


def train(epochs, threads):
    torch.set_num_threads(threads)
    torch.set_num_interop_threads(1)
    torch.manual_seed(4129)
    rng=random.Random(941)
    rows=records('train')
    tune=records('tune')
    model=load(PARENT/'results/nanodet-nx500-epoch10.pt').to(memory_format=torch.channels_last)
    output=HERE/'results'
    output.mkdir(exist_ok=True)
    measures={size:[split_item(r,size,random.Random(915+i),False) for i,r in enumerate(tune)]
              for size in SIZES}
    optimizer=torch.optim.AdamW([{'params':model.backbone.parameters(),'lr':.00038},
                                 {'params':model.fpn.parameters(),'lr':.00056},
                                 {'params':model.head.parameters(),'lr':.00075}],weight_decay=.0001)
    grids={size:priors('cpu',*size) for size in SIZES}
    best=-1
    history=[]
    before=time.monotonic()
    model.eval()
    print('base-tune', score(model,measures), 'seconds', time.monotonic()-before, flush=True)
    for ep in range(epochs):
        model.train()
        rng.shuffle(rows)
        losses=[]
        for b, offset in enumerate(range(0,len(rows),40)):
            size=SIZES[(ep+b)%len(SIZES)]
            ims, labels, masks=zip(*(split_item(row,size,rng,True) for row in rows[offset:offset+40]))
            target, masks=target_batch(labels,masks,'cpu')
            pred=flat(model(normalize(np.stack(ims))))
            loss=criterion(pred,target,masks,grids[size],head_weight=2.0)
            optimizer.zero_grad(set_to_none=True)
            loss.backward()
            torch.nn.utils.clip_grad_norm_(model.parameters(),8.)
            optimizer.step()
            losses.append(float(loss.detach()))
        model.eval()
        hits,n=score(model,measures)
        info={'epoch':ep+1, 'train':float(np.mean(losses)), 'tune_head_iou50':hits,
              'tune_heads':n, 'elapsed_s':time.monotonic()-before}
        history.append(info)
        print(json.dumps(info),flush=True)
        if hits>best:
            best=hits
            torch.save({'model':model.state_dict(),'epoch':ep+1,'tune_head_hits':hits},output/'model.pt')
        if ep+1 in (6,10,15):
            for group in optimizer.param_groups:
                group['lr']*=.6
        (output/'training.json').write_text(json.dumps(history,indent=2),encoding='utf-8')


if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--epochs',type=int,default=14)
    p.add_argument('--threads',type=int,default=10)
    args=p.parse_args()
    train(args.epochs,args.threads)
