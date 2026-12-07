"""Export an offline INT8 proposal or refinement profile."""

import argparse
from pathlib import Path

from scenes_full import records, tree_rows
from train_full import calibrate, load_full
from scenes import calibration
from export_int8 import export


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('stage', choices=('coarse', 'refine'))
    parser.add_argument('checkpoint', type=Path)
    parser.add_argument('output', type=Path)
    args = parser.parse_args()
    train = records('train')
    if args.stage == 'coarse':
        size = (256, 160)
        export(args.checkpoint, output=args.output, width=size[0], height=size[1],
               calibration=calibrate(train, tree_rows('train'), size), load_model=load_full)
    else:
        size = (128, 96)
        export(args.checkpoint, output=args.output, width=size[0], height=size[1],
               calibration=calibration(train, size))


if __name__ == '__main__':
    main()
