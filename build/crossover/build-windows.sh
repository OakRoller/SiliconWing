#!/bin/bash
# Build the Windows x64 userspace components in a fresh output directory.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
out=${1:?usage: build-windows.sh NEW_OUTPUT_DIRECTORY}
mkdir -p "$out"
out=$(cd "$out" && pwd)
for tool in git meson ninja x86_64-w64-mingw32-g++ glslangValidator; do command -v "$tool" >/dev/null || { echo "Missing $tool" >&2; exit 1; }; done
if ! command -v widl >/dev/null && ! command -v widl-stable >/dev/null && ! command -v x86_64-w64-mingw32-widl >/dev/null; then
    echo "Missing Wine IDL compiler (widl or the MinGW x64 variant)" >&2
    exit 1
fi
build_project() {
    local name=$1 url=$2 tag=$3 rev=$4
    shift 4
    local src="$out/$name" build="$out/$name-build"
    git clone --depth 1 --branch "$tag" --recurse-submodules --shallow-submodules "$url" "$src"
    [[ $(git -C "$src" rev-parse HEAD) == "$rev" ]] || { echo "Unexpected $name revision" >&2; return 1; }
    git -C "$src" apply "$here/patches/$name.patch"
    meson setup "$build" "$src" --cross-file "$src/build-win64.txt" --buildtype release "$@"
}
build_project vkd3d-proton https://github.com/HansKristian-Work/vkd3d-proton.git v2.14.1 0d66699b1b1e250ef19d793f2649d9288b0808ff
ninja -C "$out/vkd3d-proton-build" libs/d3d12/d3d12.dll libs/d3d12core/d3d12core.dll
build_project dxvk https://github.com/doitsujin/dxvk.git v2.7.1 c3dd74be6baec53786d4e064a572185b70347a17 -Denable_d3d8=false -Denable_d3d9=false -Denable_d3d10=false
ninja -C "$out/dxvk-build" src/dxgi/dxgi.dll src/d3d11/d3d11.dll
mkdir -p "$out/bin"
cp "$out"/vkd3d-proton-build/libs/{d3d12/d3d12,d3d12core/d3d12core}.dll "$out/bin/"
cp "$out"/dxvk-build/src/{dxgi/dxgi,d3d11/d3d11}.dll "$out/bin/"
for probe in fence memory present; do
    x86_64-w64-mingw32-g++ -std=c++17 -O2 -static "$here/probes/$probe.cpp" -o "$out/bin/$probe.exe" -ld3d12 -ldxgi -ldxguid -luser32 -lgdi32
done
file "$out"/bin/*
