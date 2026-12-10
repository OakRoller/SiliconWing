#!/bin/bash
# Build the native GA104 VideoToolbox component using this driver's RM and NVDEC headers.
set -eu
. "$(dirname "$0")/env.sh"
src="$REPO/plugin/video/nvdec"
mesa="${MESA:-$REPO/../vendor/mesa}/src/nouveau/headers/nvidia"
product="$REPO/out/plugin/libnvdec_ga104.dylib"
mkdir -p "$(dirname "$product")"
xcrun clang -arch arm64 -mmacosx-version-min=15.0 -O2 -fblocks -fobjc-arc -fvisibility=hidden -dynamiclib \
    -I"$src/core" -I"$src/webkit" -I"$OGKM/src/common/sdk/nvidia/inc" -I"$OGKM/src/nvidia/arch/nvalloc/unix/include" \
    -I"$mesa/classes" -I"$mesa/video" "$src"/core/*.c "$src/decoder.m" \
    -framework Foundation -framework CoreMedia -framework VideoToolbox -framework CoreVideo -framework IOKit \
    -install_name @rpath/libnvdec_ga104.dylib -o "$product"
codesign -f -s - "$product"
