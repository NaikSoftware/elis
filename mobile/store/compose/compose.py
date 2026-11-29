#!/usr/bin/env python3
"""Composes the Play Store phone screenshots: caption + raw app capture -> 1080x1920 RGB PNG per locale and scene.

Raw captures come from `flutter test --no-pub --update-goldens --dart-define=STORE_OUT=<mobile>/build/store/raw test/store/`.
Run from anywhere: `python3 store/compose/compose.py [--order a,b,...] [--captions DIR]`.
"""
import argparse
import html
import json
import subprocess
import sys
import tempfile
from pathlib import Path

from PIL import Image

HERE = Path(__file__).resolve().parent
MOBILE = HERE.parent.parent
RAW = MOBILE / 'build/store/raw'
WORK = MOBILE / 'build/store/compose'
FASTLANE = MOBILE / 'android/fastlane/metadata/android'
LOCALES = {'en': 'en-US', 'uk': 'uk', 'ru': 'ru-RU'}
ORDER = 'home,chat_claude,prompt_card,term_codex,new_session,ask_elis,chat_agy,computers'
SIZE = (1080, 1920)


def render(page: Path, png: Path, profile: str) -> None:
    subprocess.run(
        ['timeout', '60', 'google-chrome', '--headless=new', '--disable-gpu', '--hide-scrollbars',
         '--force-device-scale-factor=1', f'--window-size={SIZE[0]},{SIZE[1]}', '--virtual-time-budget=3000',
         '--allow-file-access-from-files', f'--user-data-dir={profile}', f'--screenshot={png}', page.as_uri()],
        check=True, capture_output=True)
    img = Image.open(png)
    if img.size != SIZE:
        sys.exit(f'{png}: Chrome rendered {img.size}, expected {SIZE}')
    img.convert('RGB').save(png)  # Play rejects alpha


def text(s: str) -> str:
    return html.escape(s).replace(' — ', ' — ')  # a dash never starts a line


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument('--order', default=ORDER, help=f'comma-separated scenes; position = file number (default {ORDER})')
    ap.add_argument('--captions', type=Path, default=MOBILE / 'store/copy', help='dir with <locale>.json holding captions[scene]')
    args = ap.parse_args()
    scenes = args.order.split(',')
    template = (HERE / 'template.html').read_text()
    WORK.mkdir(parents=True, exist_ok=True)
    missing = []
    with tempfile.TemporaryDirectory(dir=WORK) as profile:
        for loc, fl in LOCALES.items():
            captions = json.loads((args.captions / f'{loc}.json').read_text())['captions']
            out = FASTLANE / fl / 'images/phoneScreenshots'
            out.mkdir(parents=True, exist_ok=True)
            for n, scene in enumerate(scenes, 1):
                shot = RAW / loc / f'{scene}.png'
                if not shot.exists() or scene not in captions:
                    missing.append(f'{loc}/{scene}')
                    continue
                cap = captions[scene]
                page = WORK / f'{loc}_{scene}.html'
                page.write_text(template.replace('{{LANG}}', loc)
                                .replace('{{FONT}}', (MOBILE / 'assets/fonts/Inter.ttf').as_uri())
                                .replace('{{SHOT}}', shot.as_uri())
                                .replace('{{HEADLINE}}', text(cap['headline']))
                                .replace('{{SUB}}', text(cap['sub'])))
                for stale in out.glob(f'*_{scene}.png'):  # a reordered scene keeps one file
                    if stale.name.split('_', 1)[0].isdigit() and stale.name.split('_', 1)[1] == f'{scene}.png':
                        stale.unlink()
                png = out / f'{n}_{scene}.png'
                render(page, png, profile)
                print(png.relative_to(MOBILE))
    if missing:
        sys.exit('skipped, no capture or caption: ' + ' '.join(missing))


if __name__ == '__main__':
    main()
