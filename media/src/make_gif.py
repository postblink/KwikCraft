#!/usr/bin/env python3
"""Build media/kwikcraft-demo.gif from the cropped screenshots."""
import pathlib

from PIL import Image, ImageDraw, ImageFont

HERE = pathlib.Path(__file__).resolve().parent
MEDIA = HERE.parent
SCENES = [
    ('craft-list', "Ranked by what's worth making right now", 3000),
    ('plan-detail', 'Open one: what you have and what to buy', 3200),
    ('buy-quote', 'See the live total before you click Buy', 3200),
    ('ready-to-craft', 'Materials in your bags: ready to craft', 3000),
    ('scorecard', 'Later, see how the sales compared with the plan', 3600),
]
BAR, WIDTH = 76, 968
INK, TEXT = (18, 20, 26), (243, 233, 210)

shots = [Image.open(MEDIA / 'screenshots' / f'{name}.png').convert('RGB') for name, _, _ in SCENES]
height = max(shot.height for shot in shots)
font = ImageFont.truetype(str(HERE / 'fonts' / 'AlegreyaSans-Medium.ttf'), 36)
frames = []
for shot, (_, caption, _) in zip(shots, SCENES):
    canvas = Image.new('RGB', (WIDTH, height + BAR), INK)
    canvas.paste(shot, ((WIDTH - shot.width) // 2, BAR + (0 if shot.width == WIDTH else (height - shot.height) // 2)))
    draw = ImageDraw.Draw(canvas)
    draw.text(((WIDTH - draw.textlength(caption, font=font)) / 2, 15), caption, font=font, fill=TEXT)
    canvas = canvas.resize((726, round(canvas.height * 726 / WIDTH)), Image.LANCZOS)
    frames.append(canvas.quantize(colors=256, method=Image.Quantize.MEDIANCUT, dither=Image.Dither.NONE))
out = MEDIA / 'kwikcraft-demo.gif'
frames[0].save(out, save_all=True, append_images=frames[1:], duration=[s[2] for s in SCENES], loop=0, optimize=True, disposal=1)
print(out.name, frames[0].size, out.stat().st_size)
