#!/usr/bin/env python3
"""Writes store/copy/<loc>.json into the fastlane tree, releaseNotes as the pubspec build's changelog,
and checks every asset against Play's limits."""
import json
import re
import shutil
import sys
from pathlib import Path

from PIL import Image

MOBILE = Path(__file__).resolve().parent.parent
META = MOBILE / 'android/fastlane/metadata/android'
LOCALES = {'en': 'en-US', 'uk': 'uk', 'ru': 'ru-RU'}
VERSION_CODE = re.search(r'^version: *[0-9.]+\+(\d+)', (MOBILE / 'pubspec.yaml').read_text(), re.M).group(1)  # Play's versionCode
BANNED = ('best', '#1', 'top ', 'download now', 'install now', 'free', 'sale', 'discount')

errors = []
for loc, fl in LOCALES.items():
    c = json.loads((MOBILE / f'store/copy/{loc}.json').read_text())
    d = META / fl
    for name, key, limit in (('title.txt', 'title', 30), ('short_description.txt', 'short', 80), ('full_description.txt', 'full', 4000)):
        if len(c[key]) > limit:
            errors.append(f'{fl} {key}: {len(c[key])} > {limit}')
        (d / name).write_text(c[key].strip() + '\n')
    (d / 'changelogs').mkdir(exist_ok=True)
    if len(c['releaseNotes']) > 500:
        errors.append(f'{fl} releaseNotes > 500')
    (d / 'changelogs' / f'{VERSION_CODE}.txt').write_text(c['releaseNotes'].strip() + '\n')
    for k, v in [*c['alt'].items(), ('featureAlt', c['featureAlt'])]:
        if len(v) > 140:
            errors.append(f'{fl} alt {k}: {len(v)} > 140')
    if any(w in c['short'].lower() for w in BANNED):
        errors.append(f'{fl} short has a banned word')
    if fl != 'en-US':
        (d / 'images').mkdir(parents=True, exist_ok=True)
        shutil.copy(META / 'en-US/images/icon.png', d / 'images/icon.png')

    for png, size, mode in [('images/icon.png', (512, 512), 'RGBA'), ('images/featureGraphic.png', (1024, 500), 'RGB')]:
        im = Image.open(d / png)
        if im.size != size or im.mode != mode:
            errors.append(f'{fl} {png}: {im.size} {im.mode}')
    shots = sorted((d / 'images/phoneScreenshots').glob('*.png'))
    if not 2 <= len(shots) <= 8:
        errors.append(f'{fl}: {len(shots)} screenshots')
    for s in shots:
        im = Image.open(s)
        if im.size != (1080, 1920) or im.mode != 'RGB' or s.stat().st_size > 8 << 20:
            errors.append(f'{fl} {s.name}: {im.size} {im.mode}')

print('\n'.join(errors) or 'all assets within Play limits')
sys.exit(1 if errors else 0)
