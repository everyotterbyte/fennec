#!/bin/sh
# Redraws title-light.png and title-dark.png from title.html with Chrome.
set -e
cd "$(dirname "$0")"
chrome="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
page="file://$PWD/title.html"
size=$("$chrome" --headless --virtual-time-budget=2000 --dump-dom "$page" 2>/dev/null | sed -n 's/.*<title>\([0-9]*\)x\([0-9]*\)<.*/\1,\2/p')
for theme in light:9A5B25 dark:E0A262; do
  "$chrome" --headless --hide-scrollbars --default-background-color=00000000 \
    --force-device-scale-factor=2 --window-size="$size" --virtual-time-budget=2000 \
    --screenshot="title-${theme%%:*}.png" "$page?c=${theme##*:}" 2>/dev/null
done
