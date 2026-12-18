# Promo video

`docs/media/` holds the promo video for the README and the GitHub Pages site:

| File | What it is |
| --- | --- |
| `askdroid-promo.mp4` | 1920×1080, H.264, 30 fps, 29.5 s, silent |
| `askdroid-promo.webm` | VP9 fallback |
| `askdroid-promo-poster.png` | Poster frame (the finished-answer scene) |
| `askdroid-promo.gif` | Animated GIF for the README |

## How it is made

AskDroid is a macOS app, so `build-promo.py` runs on any OS with Python,
Pillow, numpy and ffmpeg. It does not mock the UI: it composites the real HUD
renders in `docs/screenshots/` (written by `scripts/render-screenshots.sh`,
the app's own `AskDroidScreenshots` tool) and `docs/icon.png` into six captioned
scenes and an intro/outro card, then encodes MP4, WebM, GIF and the poster.

Refresh the screenshots first after a HUD change:

```bash
./scripts/render-screenshots.sh
python tools/promo/build-promo.py
python tools/promo/build-promo.py --stills   # also write key frames to out/promo/stills/
```

`out/` is ignored by git.
