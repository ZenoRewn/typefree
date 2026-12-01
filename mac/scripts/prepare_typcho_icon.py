#!/usr/bin/env python3
"""Package the chosen Azure-generated artwork. Author: Zeno Ren.

Uses only local images. Does not call an image API or alter the source artwork.
"""
from pathlib import Path
from PIL import Image, ImageDraw
import argparse
import subprocess
import tempfile

parser = argparse.ArgumentParser()
parser.add_argument('source', type=Path)
parser.add_argument('--resources', type=Path, default=Path(__file__).resolve().parents[1] / 'Resources')
args = parser.parse_args()
art = Image.open(args.source).convert('RGB')
if art.size != (1024, 1024):
    raise SystemExit('Expected the original 1024 x 1024 chosen artwork')
args.resources.mkdir(parents=True, exist_ok=True)
# Unmasked master: suitable for a future iOS asset catalog; system supplies its mask.
art.save(args.resources / 'TypchoMark.png')
# macOS icon: consistent optical size and a clean, antialiased rounded tile.
scale = 2
size = 1024 * scale
inset = 100 * scale
side = size - 2 * inset
mask = Image.new('L', (side, side), 0)
ImageDraw.Draw(mask).rounded_rectangle((0, 0, side - 1, side - 1), radius=184 * scale, fill=255)
icon = Image.new('RGBA', (size, size), (0, 0, 0, 0))
icon.paste(art.resize((side, side), Image.Resampling.LANCZOS), (inset, inset), mask)
icon = icon.resize((1024, 1024), Image.Resampling.LANCZOS)
with tempfile.TemporaryDirectory(prefix='typcho-icon-') as tmp:
    iconset = Path(tmp) / 'Typcho.iconset'
    iconset.mkdir()
    for points in (16, 32, 128, 256, 512):
        for density in (1, 2):
            pixels = points * density
            suffix = '@2x' if density == 2 else ''
            icon.resize((pixels, pixels), Image.Resampling.LANCZOS).save(iconset / f'icon_{points}x{points}{suffix}.png')
    subprocess.run(['iconutil', '-c', 'icns', str(iconset), '-o', str(args.resources / 'Typcho.icns')], check=True)
print('Prepared Typcho.icns and TypchoMark.png from', args.source)
