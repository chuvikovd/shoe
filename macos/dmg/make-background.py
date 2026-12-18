#!/usr/bin/env python3
"""Generate Shoe's Retina-ready DMG installer background (1x + 2x TIFF).

Matches Shoe's quiet charcoal/warm-cream aesthetic (macos/icon/make-icon.py
and macos/site/base.css). Requires rsvg-convert and macOS tiffutil.

Usage: make-background.py <output.tiff>
"""

import os
import subprocess
import sys
import tempfile

W = 640
H = 400


def svg() -> str:
    # macOS Finder always draws icon labels in black over custom DMG background
    # images (even in Dark Mode). Pair a dark charcoal stage (blending into
    # Finder's dark chrome) with a soft warm-stone nameplate strip along the
    # bottom of each card so black labels stay crisp, balanced, and dark-friendly.
    return f'''<?xml version="1.0" encoding="UTF-8"?>
<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{H}" viewBox="0 0 {W} {H}">
 <defs>
  <linearGradient id="bg" x1="0" y1="0" x2="0" y2="1">
   <stop offset="0" stop-color="#1e1e20"/>
   <stop offset="1" stop-color="#131315"/>
  </linearGradient>
  <radialGradient id="glow" cx="50%" cy="40%" r="54%">
   <stop offset="0" stop-color="#fbf1c7" stop-opacity="0.06"/>
   <stop offset="1" stop-color="#fbf1c7" stop-opacity="0"/>
  </radialGradient>
  <linearGradient id="plate" x1="0" y1="0" x2="0" y2="1">
   <stop offset="0" stop-color="#dfddd7"/>
   <stop offset="1" stop-color="#d4d2cb"/>
  </linearGradient>
  <clipPath id="c1"><rect x="78" y="64" width="216" height="184" rx="26"/></clipPath>
  <clipPath id="c2"><rect x="346" y="64" width="216" height="184" rx="26"/></clipPath>
 </defs>

 <!-- Seamless dark studio base -->
 <rect width="{W}" height="{H}" fill="url(#bg)"/>
 <rect width="{W}" height="{H}" fill="url(#glow)"/>

 <!-- Left card (Shoe) -->
 <g clip-path="url(#c1)">
  <rect x="78" y="64" width="216" height="184" fill="#ffffff" fill-opacity="0.032"/>
  <rect x="78" y="202" width="216" height="46" fill="url(#plate)"/>
  <line x1="78" y1="202" x2="294" y2="202" stroke="#000000" stroke-opacity="0.22" stroke-width="1"/>
 </g>
 <rect x="78.375" y="64.375" width="215.25" height="183.25" rx="25.625"
       fill="none" stroke="#ffffff" stroke-opacity="0.11" stroke-width="0.75"/>

 <!-- Right card (Applications) -->
 <g clip-path="url(#c2)">
  <rect x="346" y="64" width="216" height="184" fill="#ffffff" fill-opacity="0.032"/>
  <rect x="346" y="202" width="216" height="46" fill="url(#plate)"/>
  <line x1="346" y1="202" x2="562" y2="202" stroke="#000000" stroke-opacity="0.22" stroke-width="1"/>
 </g>
 <rect x="346.375" y="64.375" width="215.25" height="183.25" rx="25.625"
       fill="none" stroke="#ffffff" stroke-opacity="0.11" stroke-width="0.75"/>

 <!-- Minimal hairline arrow -->
 <g stroke="#f5f5f4" stroke-opacity="0.44" stroke-width="1.8"
    stroke-linecap="round" stroke-linejoin="round" fill="none">
  <line x1="305" y1="156" x2="335" y2="156"/>
  <polyline points="326,148 335,156 326,164"/>
 </g>

 <!-- Quiet instruction caption (stays clear of optional Finder status bar) -->
 <text x="320" y="300" text-anchor="middle"
       font-family="-apple-system, BlinkMacSystemFont, 'SF Pro Text', 'Helvetica Neue', sans-serif"
       font-size="12.5" font-weight="400" letter-spacing="0.1"
       fill="#f5f5f4" fill-opacity="0.48">Drag Shoe to Applications</text>
</svg>
'''


def main() -> None:
    if len(sys.argv) != 2:
        sys.exit(f"usage: {sys.argv[0]} <output.tiff>")
    out = os.path.abspath(sys.argv[1])
    os.makedirs(os.path.dirname(out), exist_ok=True)

    with tempfile.TemporaryDirectory() as tmp:
        svg_path = os.path.join(tmp, 'bg.svg')
        png1 = os.path.join(tmp, 'bg.png')
        png2 = os.path.join(tmp, 'bg@2x.png')
        with open(svg_path, 'w', encoding='utf-8') as f:
            f.write(svg())

        subprocess.run(['rsvg-convert', '-w', str(W), '-h', str(H), svg_path, '-o', png1], check=True)
        subprocess.run(['rsvg-convert', '-w', str(W * 2), '-h', str(H * 2), svg_path, '-o', png2], check=True)
        subprocess.run(['tiffutil', '-cathidpicheck', png1, png2, '-out', out], check=True)


if __name__ == '__main__':
    main()
