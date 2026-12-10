#!/bin/bash
# Assemble the native arm64e driver using the pinned sources prepared by build-host.sh.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../.." && pwd)
workspace=$(cd "${1:?usage: build-native-package.sh HOST_BUILD_DIRECTORY}" && pwd)
export MESA="$workspace/mesa" OGKM="$workspace/ogkm" OUT="$workspace/host-tools"
export VULKAN_HEADERS="$MESA/include"
export PATH="$(dirname "$(rustup which rustc)"):${CARGO_HOME:-$HOME/.cargo}/bin:$PATH"
[[ -x "$OUT/clc-prefix/bin/mesa_clc" ]] || { echo "Run build-host.sh first" >&2; exit 1; }
cd "$repo"
bash build/arm64/build_nvk.sh
bash build/arm64/build_nvk_x86_64.sh
bash build/arm64/build_rm.sh
bash build/arm64/build_nvrm.sh
bash build/arm64/build_nvaccel_arm.sh
bash build/arm64/build_plugin.sh universal
cargo build --locked --release --lib --manifest-path translator/wrapper/Cargo.toml --target-dir out/translator
cargo build --locked --release --lib --manifest-path translator/wrapper/Cargo.toml --target-dir out/translator --target x86_64-apple-darwin
mkdir -p out/usenv
frameworks=(-framework Metal -framework CoreGraphics -framework Foundation)
xcrun clang -arch arm64 -arch x86_64 -dynamiclib -fobjc-arc tools/arm64-probes/usenv_interpose.m \
    "${frameworks[@]}" -install_name @rpath/libusenv.dylib -o out/usenv/libusenv.dylib
xcrun clang -arch arm64 -arch x86_64 -fobjc-arc tools/arm64-probes/defaultdev.m \
    "${frameworks[@]}" -o out/usenv/defaultdev
NVMTL_ADHOC_ONLY=1 bash build/arm64/package.sh
(cd out/package-arm64 && shasum -a 256 --strict -c SHA256SUMS --quiet)
