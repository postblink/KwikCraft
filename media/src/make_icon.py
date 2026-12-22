#!/usr/bin/env python3
"""Generate the KwikCraft brand mark: a gold-collared flask with a coin in the brew.

Palette, outline weight and grain follow the KwikLegacy and KwikWays icons. Also writes the
in-game icon (Art/KwikCraft.tga) when rsvg-convert and Pillow are available.
"""
import pathlib
import subprocess

from PIL import Image

LIGHT, DARK, INK = '#F7C84F', '#D99A32', '#171719'
PARCHMENT, SHADE, BG = '#F3E9D2', '#D2BE94', '#12141A'
BREW, BREW_DARK = '#3FA98A', '#2B7F69'
FLASK = 'M432,250 L592,250 L592,404 C716,446 800,548 800,662 C800,806 676,900 512,900 C348,900 224,806 224,662 C224,548 308,446 432,404 Z'

mark = f'''  <defs><clipPath id="flask"><path d="{FLASK}"/></clipPath></defs>
  <path d="{FLASK}" fill="{PARCHMENT}"/>
  <g clip-path="url(#flask)">
    <rect x="512" y="230" width="300" height="690" fill="{SHADE}"/>
    <path d="M200,592 Q356,544 512,592 T824,592 V920 H200 Z" fill="{BREW}"/>
    <path d="M512,592 Q668,640 824,592 V920 H512 Z" fill="{BREW_DARK}"/>
    <path d="M200,592 Q356,544 512,592 T824,592" fill="none" stroke="{INK}" stroke-width="14"/>
  </g>
  <path d="{FLASK}" fill="none" stroke="{INK}" stroke-width="24" stroke-linejoin="round"/>
  <path d="M296,640 C300,576 344,520 404,490" fill="none" stroke="#fff" stroke-opacity="0.75" stroke-width="20" stroke-linecap="round"/>
  <rect x="396" y="206" width="232" height="66" rx="16" fill="{LIGHT}"/>
  <path d="M512,206 H612 a16,16 0 0 1 16,16 V256 a16,16 0 0 1 -16,16 H512 Z" fill="{DARK}"/>
  <rect x="396" y="206" width="232" height="66" rx="16" fill="none" stroke="{INK}" stroke-width="22"/>
  <path d="M452,206 L464,124 H560 L572,206 Z" fill="#A9744A" stroke="{INK}" stroke-width="22" stroke-linejoin="round"/>
  <circle cx="512" cy="708" r="128" fill="{LIGHT}"/>
  <path d="M512,580 a128,128 0 0 1 0,256 Z" fill="{DARK}"/>
  <circle cx="512" cy="708" r="128" fill="none" stroke="{INK}" stroke-width="20"/>
  <circle cx="512" cy="708" r="94" fill="none" stroke="{INK}" stroke-opacity="0.45" stroke-width="8"/>
  <path d="M512,636 L536,684 L584,708 L536,732 L512,780 L488,732 L440,708 L488,684 Z" fill="{PARCHMENT}" stroke="{INK}" stroke-width="10" stroke-linejoin="round"/>
'''
HEAD = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="1024" height="1024">\n  <title>KwikCraft</title>\n'
back = f'''  <defs>
    <filter id="grain" x="0" y="0" width="100%" height="100%">
      <feTurbulence type="fractalNoise" baseFrequency="0.85" numOctaves="2" seed="7" result="noise"/>
      <feColorMatrix in="noise" type="matrix" values="0 0 0 0 0.30  0 0 0 0 0.34  0 0 0 0 0.40  0 0 0 0.22 0"/>
    </filter>
    <radialGradient id="vignette" cx="50%" cy="46%" r="70%">
      <stop offset="0%" stop-color="#1E2230"/><stop offset="100%" stop-color="{BG}"/>
    </radialGradient>
  </defs>
  <rect width="1024" height="1024" fill="url(#vignette)"/>
  <rect width="1024" height="1024" filter="url(#grain)"/>
'''
media = pathlib.Path(__file__).resolve().parent.parent
(media / 'kwikcraft-icon.svg').write_text(HEAD + back + mark + '</svg>\n')
(media / 'kwikcraft-mark.svg').write_text(HEAD + mark + '</svg>\n')
subprocess.run(['rsvg-convert', '-w', '512', '-o', media / 'kwikcraft-icon-512.png', media / 'kwikcraft-icon.svg'], check=True)
icon = Image.open(media / 'kwikcraft-icon-512.png').convert('RGBA').crop((40, 40, 472, 472)).resize((64, 64), Image.LANCZOS)
icon.save(media.parent / 'Art' / 'KwikCraft.tga', compression=None)
