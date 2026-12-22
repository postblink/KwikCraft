#!/usr/bin/env python3
"""Crop the 2x showcase renders into media/screenshots and rebuild the demo GIF.

usage: crops.py <render-dir> <media-dir>
At --width 3200 --height 1800 --ui-scale 2 one UI unit is two pixels. Crops are found
from the panel's gold border, so they follow the panel's own height.
"""
import pathlib
import subprocess
import sys

from PIL import Image

render, media = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
shots = media / 'screenshots'
shots.mkdir(parents=True, exist_ok=True)


def is_border(pixel):
    r, g, b = pixel
    return r > 120 and r > g > b and r - b > 50


def panel(name, left, width):
    """The panel's top is at 40 units; walk down its left border to find the bottom."""
    image = Image.open(render / f'hd_{name}.png').convert('RGB')
    columns = range(left - 4, left + 8)
    bottom = max(y for y in range(80, image.height) if any(is_border(image.getpixel((x, y))) for x in columns))
    return image.crop((left, 80, left + width, bottom + 1))


for state, name in (('list', 'craft-list'), ('detail', 'plan-detail'), ('quote', 'buy-quote'), ('ready', 'ready-to-craft')):
    shot = panel(state, 80, 968)
    shot.save(shots / f'{name}.png', optimize=True)
    print(name, shot.size)
for state in ('scorecard', 'performance'):
    shot = Image.open(render / f'hd_{state}.png').convert('RGB').crop((1120, 80, 1960, 1064))  # 420 x 492 units
    shot.save(shots / f'{state}.png', optimize=True)
    print(state, shot.size)
subprocess.run([sys.executable, str(pathlib.Path(__file__).resolve().parent.parent / 'make_gif.py')], check=True)
