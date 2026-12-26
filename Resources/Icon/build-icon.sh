#!/bin/bash
# Resources/AppIcon.icns dosyasını bu klasördeki SVG'lerden üretir. Yalnız sistem araçları: swiftc, iconutil.
set -euo pipefail

cd "$(dirname "$0")"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
SET="$WORK/AppIcon.iconset"
mkdir "$SET"
swiftc -O render.swift -o "$WORK/render"

# Küçük boyların kendi çizimi var; 128 px ve üstü ana çizimden gelir.
draw() { "$WORK/render" "$1" "$SET/$2.png" "$3"; }
draw icon-16.svg icon_16x16 16
draw icon-32.svg icon_16x16@2x 32
draw icon-32.svg icon_32x32 32
draw icon-64.svg icon_32x32@2x 64
for size in 128 256 512; do
    draw icon.svg "icon_${size}x${size}" "$size"
    draw icon.svg "icon_${size}x${size}@2x" "$((size * 2))"
done

iconutil --convert icns --output ../AppIcon.icns "$SET"
echo "Tamam: Resources/AppIcon.icns"
