#!/bin/bash
# Build the private macOS x86_64 NVK and loader used by Wine.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../.." && pwd)
mkdir -p "${1:?usage: build-host.sh NEW_OUTPUT_DIRECTORY}"
out=$(cd "$1" && pwd)
mesa_rev=17ca6174dcc6cb22059ac343bc29f8af7800f42e
ogkm_rev=1a82fbfda8f321b056eb3568850f9316c5e465c5
export MESA="$out/mesa" OGKM="$out/ogkm" OUT="$out/host-tools"
mkdir "$MESA" "$OGKM"
export PATH="$(dirname "$(rustup which rustc)"):${CARGO_HOME:-$HOME/.cargo}/bin:$PATH"
for tool in meson ninja bindgen cbindgen glslangValidator; do
    command -v "$tool" >/dev/null || { echo "Missing $tool" >&2; exit 1; }
done
[[ -d "$(rustc --print target-libdir --target x86_64-apple-darwin)" ]] || {
    echo "Install the Rust target with rustup target add x86_64-apple-darwin" >&2
    exit 1
}
arch -x86_64 /usr/bin/true
curl -fL --retry 3 "https://gitlab.freedesktop.org/mesa/mesa/-/archive/$mesa_rev/mesa-$mesa_rev.tar.gz" -o "$out/mesa.tar.gz"
curl -fL --retry 3 "https://codeload.github.com/NVIDIA/open-gpu-kernel-modules/tar.gz/$ogkm_rev" -o "$out/ogkm.tar.gz"
(cd "$out" && shasum -a 256 -c <<'SUMS'
602ae1e398fd07c8ac5e0389051836f7cccff77de82c43ec97acdfdfeab3fc0d  mesa.tar.gz
590ee6a5a780f946322edd17f9d235c6664eb7e6839073ac0d68c0f263e7184f  ogkm.tar.gz
SUMS
)
tar -xzf "$out/mesa.tar.gz" -C "$MESA" --strip-components 1
tar -xzf "$out/ogkm.tar.gz" -C "$OGKM" --strip-components 1
for patch in "$repo/nvk/nvk-macos.patch" "$repo/build/arm64/patches/nvk-arm64.patch" \
             "$repo/build/arm64/patches/nvk-nvdec.patch" "$here/patches/nvk-wsi.patch" \
             "$here/patches/nvrm-map-lifetime.patch"; do
    (cd "$MESA" && patch --batch -p1 < "$patch")
done
(cd "$OGKM" && patch --batch -p1 < "$repo/build/arm64/patches/615-darwin-build.patch")
ln -s "$OGKM" "$MESA/src/nouveau/vulkan/nvkmd/nvrm/open-gpu-kernel-modules"
for h in cla0c0 cla197 cla1c0 cla26f; do
    dest="$OGKM/src/common/sdk/nvidia/inc/class/$h.h"
    [[ -f "$dest" ]] || cp "$MESA/src/nouveau/headers/nvidia/classes/$h.h" "$dest"
done
bash "$repo/build/arm64/build_mesa_clc.sh"
export PATH="$OUT/clc-prefix/bin:$PATH"
meson setup "$out/nvk-build" "$MESA" --cross-file "$repo/build/arm64/x86_64-apple-darwin.cross" \
    --buildtype release -Db_ndebug=true -Dvulkan-drivers=nouveau -Dgallium-drivers= -Dplatforms=macos \
    -Degl=disabled -Dglx=disabled -Dglvnd=disabled -Dllvm=disabled -Dmesa-clc=system -Dshared-glapi=disabled \
    -Dvulkan-layers= -Dtools= -Dbuild-tests=false -Dexpat=disabled -Dzstd=disabled -Dlibunwind=disabled \
    -Dlmsensors=disabled -Dvalgrind=disabled -Dxlib-lease=disabled -Dgallium-rusticl=false -Dspirv-tools=disabled
ninja -C "$out/nvk-build" src/nouveau/vulkan/libvulkan_nouveau.dylib
mkdir -p "$out/lib"
cp "$out/nvk-build/src/nouveau/vulkan/libvulkan_nouveau.dylib" "$out/lib/"
xcrun clang -arch x86_64 -dynamiclib -I"$MESA/include" "$here/entry.c" \
    -install_name @rpath/libMoltenVK.dylib -o "$out/lib/libMoltenVK.dylib"
for lib in "$out"/lib/*.dylib; do [[ $(lipo -archs "$lib") == x86_64 ]]; done
nm -gU "$out/lib/libvulkan_nouveau.dylib" > "$out/exports.txt"
for sym in vk_icdGetInstanceProcAddr nvmtl_nvk_memory_twin nvmtl_nvk_cmd_copy_va; do
    grep -q " T _${sym}$" "$out/exports.txt"
done
