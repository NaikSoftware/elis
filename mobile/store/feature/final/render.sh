#!/bin/bash
# render.sh <en|uk|ru>: renders index.html#<loc> into the fastlane featureGraphic.png (1024x500, RGB).
set -e
loc=$1
root=$(cd "$(dirname "$0")/../../.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
case $loc in en) fl=en-US;; uk) fl=uk;; ru) fl=ru-RU;; *) echo "usage: $0 en|uk|ru" >&2; exit 2;; esac
timeout 60 google-chrome --headless=new --disable-gpu --hide-scrollbars --force-device-scale-factor=1 --window-size=1024,500 \
  --virtual-time-budget=3000 --user-data-dir="$tmp/profile" --screenshot="$tmp/raw.png" "file://$root/store/feature/final/index.html#$loc" 2>/dev/null
python3 -I -c "
from PIL import Image
im = Image.open('$tmp/raw.png').convert('RGB')
assert im.size == (1024, 500), im.size
im.save('$root/android/fastlane/metadata/android/$fl/images/featureGraphic.png')
"
