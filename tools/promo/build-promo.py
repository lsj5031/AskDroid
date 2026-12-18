#!/usr/bin/env python3
"""Build the AskDroid promo video from the real app screenshots.

The app is macOS-only, so this composes the promo from the real renders that
`scripts/render-screenshots.sh` (the `AskDroidScreenshots` tool) produces from
the current HUD: composer, streaming answer, finished answer, compact pill,
session history and settings. No UI is mocked or redrawn.

Output (docs/media/):
  askdroid-promo.mp4        1920 x 1080, H.264, 30 fps, silent
  askdroid-promo.webm       VP9 fallback (when ffmpeg has libvpx-vp9)
  askdroid-promo-poster.png poster frame
  askdroid-promo.gif        animated GIF for the README

Needs ffmpeg/ffprobe with libx264 and Python with Pillow and numpy.

    python tools/promo/build-promo.py
    python tools/promo/build-promo.py --stills   # also write key frames to out/promo/stills/
"""
from __future__ import annotations

import argparse
import subprocess
import sys
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw, ImageFilter, ImageFont

ROOT = Path(__file__).resolve().parent.parent.parent
SHOTS = ROOT / "docs" / "screenshots"
ICON = ROOT / "docs" / "icon.png"
OUT_MEDIA = ROOT / "docs" / "media"
STILLS = ROOT / "out" / "promo" / "stills"

W, H, FPS = 1920, 1080, 30

INK = (245, 245, 247)
MUTED = (168, 170, 178)
FAINT = (122, 124, 134)
DEEP = (14, 14, 15)
PANEL = (24, 24, 26)
TILE = (34, 34, 38)
AMBER = (250, 158, 46)
AMBER_DEEP = (196, 114, 26)
GREEN = (115, 214, 133)
HAIRLINE = (58, 58, 64)

FONT_DIRS = (
    Path("C:/Windows/Fonts"),
    Path("/usr/share/fonts/truetype/dejavu"),
    Path("/System/Library/Fonts"),
    Path("/Library/Fonts"),
)
FONT_FILES = {
    "bold": ["segoeuib.ttf", "arialbd.ttf", "DejaVuSans-Bold.ttf"],
    "semibold": ["seguisb.ttf", "segoeuib.ttf", "arialbd.ttf", "DejaVuSans-Bold.ttf"],
    "regular": ["segoeui.ttf", "arial.ttf", "DejaVuSans.ttf"],
    "mono": ["consola.ttf", "DejaVuSansMono.ttf"],
}
_font_cache: dict[tuple[str, int], ImageFont.FreeTypeFont] = {}


def font(style: str, size: int) -> ImageFont.FreeTypeFont:
    key = (style, size)
    if key not in _font_cache:
        found = None
        for base in FONT_DIRS:
            for name in FONT_FILES[style]:
                path = base / name
                if path.exists():
                    found = ImageFont.truetype(str(path), size)
                    break
            if found:
                break
        _font_cache[key] = found or ImageFont.load_default()
    return _font_cache[key]


def draw_spaced(draw: ImageDraw.ImageDraw, xy: tuple[float, float], text: str, fnt, fill, spacing: float = 2.8) -> float:
    x, y = xy
    for ch in text:
        draw.text((x, y), ch, font=fnt, fill=fill)
        x += draw.textlength(ch, font=fnt) + spacing
    return x - xy[0] - spacing


def gradient_bg(glow_x: float = 0.80, glow_y: float = 0.0, strength: float = 0.22) -> Image.Image:
    """Charcoal vertical gradient with one amber glow, matching the HUD palette."""
    yy = np.linspace(0.0, 1.0, H, dtype=np.float32)[:, None]
    top = np.array(TILE, dtype=np.float32)
    bottom = np.array(DEEP, dtype=np.float32)
    base = top[None, None, :] * (1.0 - yy[:, :, None]) + bottom[None, None, :] * yy[:, :, None]
    xx = np.linspace(0.0, 1.0, W, dtype=np.float32)[None, :]
    gy = np.linspace(0.0, 1.0, H, dtype=np.float32)[:, None]
    g = np.exp(-(((xx - glow_x) / 0.32) ** 2 + ((gy - glow_y) / 0.42) ** 2))
    out = base + g[:, :, None] * np.array(AMBER, dtype=np.float32)[None, None, :] * strength
    out = np.clip(out, 0, 255).astype(np.uint8)
    return Image.fromarray(out, "RGB")


def add_notch_bar(img: Image.Image) -> Image.Image:
    """A slim menu-bar strip with a centered notch, to seat the HUD in context."""
    bar_h = 46
    notch_w = 300
    overlay = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    d = ImageDraw.Draw(overlay)
    d.rectangle([0, 0, W, bar_h], fill=(20, 20, 22, 235))
    d.line([(0, bar_h), (W, bar_h)], fill=(255, 255, 255, 22), width=1)
    # Notch cutout, rounded at the bottom corners.
    nx0, nx1 = (W - notch_w) // 2, (W + notch_w) // 2
    d.rounded_rectangle([nx0, -24, nx1, 40], radius=18, fill=(0, 0, 0, 255))
    # Quiet menu-bar text, so the strip reads as a Mac screen.
    f = font("semibold", 19)
    d.text((34, 11), "Finder", font=f, fill=(235, 235, 240, 210))
    for i, label in enumerate(("File", "Edit", "View", "Go", "Window", "Help")):
        d.text((128 + i * 78, 11), label, font=f, fill=(225, 225, 232, 170))
    tw = d.textlength("Tue 18 Aug  10:03", font=f)
    d.text((W - tw - 34, 11), "Tue 18 Aug  10:03", font=f, fill=(235, 235, 240, 200))
    return Image.alpha_composite(img.convert("RGBA"), overlay).convert("RGB")


def caption_panel(eyebrow: str, title: str, body: str) -> Image.Image:
    """Base slide with the text column on the left and a notch bar on top."""
    img = gradient_bg(0.86, -0.10, 0.20)
    img = add_notch_bar(img)
    draw = ImageDraw.Draw(img)
    x = 128
    draw_spaced(draw, (x, 388), eyebrow.upper(), font("bold", 20), AMBER, 3.4)
    y = 432
    size = 62
    while size > 44:
        title_font = font("bold", size)
        if max(draw.textlength(line, font=title_font) for line in title.split("\n")) <= 560:
            break
        size -= 2
    title_font = font("bold", size)
    line_height = int(size * 1.16)
    for line in title.split("\n"):
        draw.text((x, y), line, font=title_font, fill=INK)
        y += line_height
    y += 22
    body_font = font("regular", 29)
    for line in body.split("\n"):
        draw.text((x, y), line, font=body_font, fill=MUTED)
        y += 42
    # Amber hairline under the text block.
    draw.rectangle([x, 348, x + 74, 352], fill=AMBER)
    # Soft amber glow behind the visual column.
    glow = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    ImageDraw.Draw(glow).ellipse([720, 180, 1860, 980], fill=(250, 158, 46, 42))
    glow = glow.filter(ImageFilter.GaussianBlur(120))
    return Image.alpha_composite(img.convert("RGBA"), glow).convert("RGB")


def place_shot(bg: Image.Image, shot: Image.Image, box: tuple[int, int, int, int], shadow: bool = True) -> Image.Image:
    """Paste a real app screenshot, fit inside box, with a soft drop shadow."""
    bx, by, bw, bh = box
    scale = min(bw / shot.width, bh / shot.height)
    nw, nh = int(shot.width * scale), int(shot.height * scale)
    resized = shot.resize((nw, nh), Image.LANCZOS)
    px = bx + (bw - nw) // 2
    py = by + (bh - nh) // 2
    out = bg.convert("RGBA")
    if shadow:
        sh = Image.new("RGBA", (W, H), (0, 0, 0, 0))
        ImageDraw.Draw(sh).rounded_rectangle([px - 6, py + 10, px + nw + 6, py + nh + 26], radius=34, fill=(0, 0, 0, 170))
        sh = sh.filter(ImageFilter.GaussianBlur(26))
        out = Image.alpha_composite(out, sh)
    out.paste(resized, (px, py), resized)
    return out.convert("RGB")


def open_shot(name: str) -> Image.Image:
    return Image.open(SHOTS / name).convert("RGBA")


def scene_composer() -> Image.Image:
    bg = caption_panel("Summon", "Press one hotkey.", "From any app, Ctrl-Cmd-D drops the HUD\nfrom the notch. No Dock icon,\nno menu bar item.")
    return place_shot(bg, open_shot("composer.png"), (690, 250, 1110, 560))


def scene_progress() -> Image.Image:
    bg = caption_panel("While it works", "Watch it stream.", "Elapsed time, token counts and\nlive text. Steer or queue a\nfollow-up from the composer.")
    return place_shot(bg, open_shot("progress.png"), (690, 170, 1110, 780))


def scene_answer() -> Image.Image:
    bg = caption_panel("When it finishes", "Keep the answer.", "Copy it, or open the Markdown\nfile saved to Application Support.\nPaste or drop images into a question.")
    return place_shot(bg, open_shot("answer.png"), (690, 230, 1110, 660))


def scene_pill() -> Image.Image:
    # One notch bar at the top with the real compact-pill render seated on it,
    # and the caption placed in the lower half so nothing overlaps.
    bg = gradient_bg(0.5, 0.85, 0.20)
    bg = add_notch_bar(bg)
    pill = open_shot("pill.png")
    pw = 1176  # 1.5x the 784 px render: 32 pt pill shown large and crisp
    ph = int(pill.height * pw / pill.width)
    pill_big = pill.resize((pw, ph), Image.LANCZOS)
    rgba = bg.convert("RGBA")
    sh = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    ImageDraw.Draw(sh).rectangle([(W - pw) // 2, 0, (W + pw) // 2, ph], fill=(0, 0, 0, 140))
    sh = sh.filter(ImageFilter.GaussianBlur(16))
    rgba = Image.alpha_composite(rgba, sh)
    rgba.paste(pill_big, ((W - pw) // 2, 0), pill_big)
    img = rgba.convert("RGB")
    draw = ImageDraw.Draw(img)
    x = 128
    draw.rectangle([x, 606, x + 74, 610], fill=AMBER)
    draw_spaced(draw, (x, 640), "GET OUT OF THE WAY", font("bold", 20), AMBER, 3.4)
    draw.text((x, 682), "Hide it. A pill stays.", font=font("bold", 62), fill=INK)
    body_font = font("regular", 29)
    y = 778
    for line in ("Esc collapses the HUD to a compact", "pill beside the notch. Finished runs", "fade; failures stay until you look."):
        draw.text((x, y), line, font=body_font, fill=MUTED)
        y += 42
    return img


def scene_history() -> Image.Image:
    bg = caption_panel("Pick up a thread", "Resume past sessions.", "Browse saved Pi or Droid\nsessions for this workspace or\nevery folder, and reopen one.")
    return place_shot(bg, open_shot("history.png"), (690, 200, 1110, 740))


def scene_settings() -> Image.Image:
    bg = caption_panel("Make it yours", "Engine, model, hotkey.", "Pi is the default. Switch to Droid,\nset a model or hotkey, or leave\nfields blank for the CLI defaults.")
    return place_shot(bg, open_shot("settings.png"), (760, 110, 980, 900))


def intro_card() -> Image.Image:
    img = gradient_bg(0.5, 0.45, 0.30)
    icon = Image.open(ICON).convert("RGBA")
    icon.thumbnail((210, 210), Image.LANCZOS)
    glow = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    ImageDraw.Draw(glow).ellipse([W / 2 - 240, 150, W / 2 + 240, 430], fill=(250, 158, 46, 120))
    glow = glow.filter(ImageFilter.GaussianBlur(80))
    img = Image.alpha_composite(img.convert("RGBA"), glow).convert("RGB")
    img.paste(icon, ((W - icon.width) // 2, 182), icon)
    draw = ImageDraw.Draw(img)
    title = "AskDroid"
    tf = font("bold", 104)
    tw = draw.textlength(title, font=tf)
    draw.text(((W - tw) / 2, 438), title, font=tf, fill=INK)
    sub = "Ask Pi or Droid from your Mac notch"
    sf = font("semibold", 42)
    sw = draw.textlength(sub, font=sf)
    draw.text(((W - sw) / 2, 576), sub, font=sf, fill=MUTED)
    small = "MACOS NOTCH HUD   ·   PI OR DROID   ·   FREE AND OPEN SOURCE"
    smf = font("bold", 20)
    probe = ImageDraw.Draw(Image.new("RGBA", (10, 10)))
    total = sum(probe.textlength(c, font=smf) + 3.0 for c in small) - 3.0
    draw_spaced(draw, ((W - total) / 2, 684), small, smf, AMBER, 3.0)
    return img


def outro_card() -> Image.Image:
    img = gradient_bg(0.5, 1.0, 0.32)
    icon = Image.open(ICON).convert("RGBA")
    icon.thumbnail((140, 140), Image.LANCZOS)
    img.paste(icon, ((W - icon.width) // 2, 196), icon)
    draw = ImageDraw.Draw(img)
    head = "One hotkey. One answer. From the notch."
    hf = font("bold", 56)
    hw = draw.textlength(head, font=hf)
    draw.text(((W - hw) / 2, 392), head, font=hf, fill=INK)
    url = "github.com/lsj5031/AskDroid"
    uf = font("semibold", 38)
    uw = draw.textlength(url, font=uf)
    draw.text(((W - uw) / 2, 506), url, font=uf, fill=AMBER)
    pill_text = "Download for macOS"
    pf = font("bold", 32)
    probe = ImageDraw.Draw(Image.new("RGBA", (10, 10)))
    box = probe.textbbox((0, 0), pill_text, font=pf)
    tw, th = box[2] - box[0], box[3] - box[1]
    pw, ph = tw + 96, th + 46
    pill = Image.new("RGBA", (pw, ph), (0, 0, 0, 0))
    ImageDraw.Draw(pill).rounded_rectangle([0, 0, pw - 1, ph - 1], radius=ph // 2, fill=AMBER)
    ImageDraw.Draw(pill).text(((pw - tw) / 2 - box[0], (ph - th) / 2 - box[1]), pill_text, font=pf, fill=(22, 14, 4))
    img.paste(pill, ((W - pw) // 2, 610), pill)
    small = "macOS 14+   ·   Needs Pi or Droid CLI   ·   Windows client: AskDroid-win   ·   MIT"
    smf = font("regular", 26)
    sw = draw.textlength(small, font=smf)
    draw.text(((W - sw) / 2, 742), small, font=smf, fill=MUTED)
    return img


SCENES = [
    ("composer", 4.2, scene_composer),
    ("progress", 4.8, scene_progress),
    ("answer", 4.8, scene_answer),
    ("pill", 3.6, scene_pill),
    ("history", 4.0, scene_history),
    ("settings", 4.4, scene_settings),
]
INTRO_SECONDS = 2.6
OUTRO_SECONDS = 3.2
CROSS_SECONDS = 0.3


def encode_mp4(frames, out_path: Path) -> None:
    cmd = [
        "ffmpeg", "-y", "-v", "error",
        "-f", "rawvideo", "-pix_fmt", "rgb24", "-s", f"{W}x{H}", "-r", str(FPS), "-i", "-",
        "-c:v", "libx264", "-preset", "slow", "-crf", "19", "-pix_fmt", "yuv420p",
        "-movflags", "+faststart", "-an", str(out_path),
    ]
    enc = subprocess.Popen(cmd, stdin=subprocess.PIPE)
    assert enc.stdin is not None
    try:
        for frame in frames:
            enc.stdin.write(frame)
    finally:
        enc.stdin.close()
    if enc.wait() != 0:
        raise SystemExit("ffmpeg mp4 encode failed")


def has_encoder(name: str) -> bool:
    out = subprocess.run(["ffmpeg", "-hide_banner", "-encoders"], capture_output=True, text=True)
    return name in out.stdout


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--stills", action="store_true")
    args = parser.parse_args()

    OUT_MEDIA.mkdir(parents=True, exist_ok=True)
    for name in ("composer.png", "progress.png", "answer.png", "pill.png", "history.png", "settings.png"):
        if not (SHOTS / name).exists():
            raise SystemExit(f"missing screenshot: {SHOTS / name}")

    intro = intro_card()
    outro = outro_card()
    renders = [(name, dur, fn()) for name, dur, fn in SCENES]
    segments = [("intro", INTRO_SECONDS, intro)] + [(n, d, im) for n, d, im in renders] + [("outro", OUTRO_SECONDS, outro)]

    if args.stills:
        STILLS.mkdir(parents=True, exist_ok=True)
        for name, _, im in segments:
            im.save(STILLS / f"{name}.png", optimize=True)
        print(f"[promo] stills in {STILLS}")

    overlap = int(round(CROSS_SECONDS * FPS))
    counts = [int(round(dur * FPS)) for _, dur, _ in segments]
    total_out = sum(c - overlap for c in counts) + overlap
    print(f"[promo] {len(SCENES)} scenes, {total_out} frames, {total_out / FPS:.1f}s")

    images = [im for _, _, im in segments]

    # Pick the poster from the middle of the finished-answer scene.
    poster_target = None
    cursor = 0
    for i, (name, _, _) in enumerate(segments):
        seg_out = counts[i] - (overlap if i < len(segments) - 1 else 0)
        if name == "answer":
            poster_target = cursor + int(seg_out * 0.55)
        cursor += seg_out

    poster_holder: dict[str, Image.Image] = {}

    def timeline():
        out_index = 0

        def emit(frame):
            nonlocal out_index
            if out_index == poster_target:
                poster_holder["image"] = frame.copy()
            out_index += 1
            return frame.tobytes()

        pending: list[Image.Image] = []
        for i, im in enumerate(images):
            frames = [im] * counts[i]
            if i == 0:
                for f in frames[: max(0, len(frames) - overlap)]:
                    yield emit(f)
                pending = frames[-overlap:]
                continue
            k = min(overlap, len(pending), len(frames))
            for j in range(k):
                alpha = (j + 1) / (k + 1)
                yield emit(Image.blend(pending[j], frames[j], alpha))
            rest = frames[k:]
            if i == len(images) - 1:
                for f in rest:
                    yield emit(f)
                pending = []
            else:
                keep = min(overlap, len(rest))
                for f in rest[: len(rest) - keep]:
                    yield emit(f)
                pending = rest[-keep:]
        assert out_index == total_out, f"emitted {out_index}, expected {total_out}"

    mp4 = OUT_MEDIA / "askdroid-promo.mp4"
    encode_mp4(timeline(), mp4)
    print(f"[promo] wrote {mp4} ({mp4.stat().st_size / 1024 / 1024:.1f} MB)")

    poster = OUT_MEDIA / "askdroid-promo-poster.png"
    if "image" not in poster_holder:
        raise SystemExit("no poster frame captured")
    poster_holder["image"].save(poster, optimize=True)
    print(f"[promo] wrote {poster} ({poster.stat().st_size / 1024:.0f} KB)")

    webm = OUT_MEDIA / "askdroid-promo.webm"
    if has_encoder("libvpx-vp9"):
        rc = subprocess.run([
            "ffmpeg", "-y", "-v", "error", "-i", str(mp4),
            "-c:v", "libvpx-vp9", "-b:v", "0", "-crf", "36", "-row-mt", "1",
            "-cpu-used", "2", "-g", "60", "-pix_fmt", "yuv420p", "-an", str(webm),
        ]).returncode
        if rc == 0:
            print(f"[promo] wrote {webm} ({webm.stat().st_size / 1024 / 1024:.1f} MB)")
        else:
            print("[promo] webm encode failed; MP4 and poster are complete", file=sys.stderr)
    else:
        print("[promo] libvpx-vp9 not available; skipped the WebM")

    gif = OUT_MEDIA / "askdroid-promo.gif"
    palette = "palettegen=stats_mode=diff"
    rc = subprocess.run([
        "ffmpeg", "-y", "-v", "error", "-i", str(mp4),
        "-vf", "fps=12,scale=960:-1:flags=lanczos,split[s0][s1];[s0]palettegen=max_colors=160:stats_mode=diff[p];[s1][p]paletteuse=dither=bayer:bayer_scale=4",
        "-loop", "0", str(gif),
    ]).returncode
    if rc == 0:
        print(f"[promo] wrote {gif} ({gif.stat().st_size / 1024 / 1024:.1f} MB)")
    else:
        print("[promo] gif encode failed", file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main())
