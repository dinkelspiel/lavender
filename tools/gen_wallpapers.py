#!/usr/bin/env python3
"""Generate lavender's bundled wallpapers (assets/wallpapers/*.jpg): soft glows on dark bases, light film grain.
Run once; the JPEGs are checked in. Needs Pillow + numpy (host only)."""
import os, numpy as np
from PIL import Image, ImageDraw, ImageFilter

W, H = 2560, 1440
OUT = os.path.join(os.path.dirname(__file__), "..", "assets", "wallpapers")

def hexrgb(h): return tuple(int(h[i:i+2], 16) for i in (0, 2, 4))

def make(name, base, glows, grain=5, seed=1):
    s = 4  # draw small, blur, upscale (smooth gradients without banding work)
    w, h = W // s, H // s
    acc = np.zeros((h, w, 3), np.float32) + np.array(hexrgb(base), np.float32)
    for (cx, cy, r, col, a) in glows:
        layer = Image.new("L", (w, h), 0)
        d = ImageDraw.Draw(layer)
        R = r * min(w, h)
        d.ellipse([cx * w - R, cy * h - R, cx * w + R, cy * h + R], fill=255)
        layer = layer.filter(ImageFilter.GaussianBlur(R * 0.55))
        m = np.asarray(layer, np.float32)[..., None] / 255.0 * a
        acc = acc * (1 - m) + np.array(hexrgb(col), np.float32) * m
    img = Image.fromarray(np.clip(acc, 0, 255).astype(np.uint8)).resize((W, H), Image.BICUBIC)
    arr = np.asarray(img, np.float32)
    rng = np.random.default_rng(seed)
    arr += rng.normal(0, grain, (H, W, 1))   # grain also hides 8-bit banding
    Image.fromarray(np.clip(arr, 0, 255).astype(np.uint8)).save(os.path.join(OUT, name + ".jpg"), quality=86, optimize=True)

os.makedirs(OUT, exist_ok=True)
make("lavender", "0e0d12", [(0.18, 0.22, 0.55, "7c3aed", 0.55), (0.85, 0.80, 0.60, "4f46e5", 0.45), (0.62, 0.10, 0.30, "f0abfc", 0.22)], seed=1)
make("nightfall", "070b14", [(0.80, 0.18, 0.55, "1d4ed8", 0.50), (0.15, 0.90, 0.50, "0e7490", 0.40), (0.50, 0.55, 0.25, "6366f1", 0.15)], seed=2)
make("ember", "120a0a", [(0.20, 0.85, 0.60, "c2410c", 0.50), (0.85, 0.20, 0.45, "be123c", 0.40), (0.55, 0.60, 0.25, "f59e0b", 0.18)], seed=3)
make("moss", "090f0c", [(0.75, 0.75, 0.60, "047857", 0.45), (0.20, 0.20, 0.50, "0f766e", 0.40), (0.50, 0.40, 0.22, "84cc16", 0.10)], seed=4)
make("graphite", "0c0c0d", [(0.30, 0.25, 0.60, "3f3f46", 0.60), (0.80, 0.85, 0.55, "27272a", 0.70)], grain=4, seed=5)
make("haze", "2a2440", [(0.20, 0.20, 0.60, "c4b5fd", 0.55), (0.85, 0.75, 0.60, "f9a8d4", 0.45), (0.55, 0.95, 0.40, "93c5fd", 0.35)], seed=6)
print("ok")
