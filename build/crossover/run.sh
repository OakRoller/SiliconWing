#!/bin/bash
# Run a Windows executable using the private x86_64 NVK, with an existing bottle.
set -euo pipefail
[[ $# -ge 2 ]] || { echo "usage: $0 HOST_LIB_DIRECTORY WINDOWS_EXECUTABLE [arguments...]" >&2; exit 2; }
if pgrep -f 'MacOS/Cyberpunk2077' >/dev/null; then
    echo "Cyberpunk 2077 is using the shared GPU" >&2
    exit 1
fi
SILICONWING_HOST_LIB=$(cd "$1" && pwd)
export SILICONWING_HOST_LIB
shift
for lib in libMoltenVK.dylib libvulkan_nouveau.dylib; do
    [[ -f "$SILICONWING_HOST_LIB/$lib" ]] || { echo "Missing $SILICONWING_HOST_LIB/$lib" >&2; exit 1; }
done
here=$(cd "$(dirname "$0")" && pwd)
exe=$1
shift
if [[ -f "$exe" ]]; then exe=$(cd "$(dirname "$exe")" && pwd)/$(basename "$exe"); fi
wine="${CROSSOVER_APP:-/Applications/CrossOver.app}/Contents/SharedSupport/CrossOver/bin/wine"
[[ -x "$wine" ]] || { echo "Set CROSSOVER_APP to the path of your CrossOver .app" >&2; exit 1; }
export NVMTL_ENABLE=1 NVMTL_SHMIRROR=0 NVK_CROSSOVER_SPLIT_MEMORY=1
# Keep descriptor updates off the Thunderbolt BAR.
export NVK_DESC_POOL_BAR=${NVK_DESC_POOL_BAR:-0}
export NVK_SYSMEM_GPU_UNCACHED=${NVK_SYSMEM_GPU_UNCACHED:-0}
# D3D12 queues share a Vulkan queue here. Submit directly to avoid CPU-side pacing.
export VKD3D_CONFIG=${VKD3D_CONFIG:-single_queue,no_staggered_submit}
# Use one mutable set for typed and raw views on the cached upload path.
if [[ $NVK_SYSMEM_GPU_UNCACHED != 1* && ",$VKD3D_CONFIG," != *,mutable_single_set,* ]]; then
    VKD3D_CONFIG+=,mutable_single_set
fi
export NVK_WINE_SECTION_FENCE=1 NVK_CROSSOVER_LOCAL_RECORDS=1 STEEL_EXACT_TEXEL_VIEWS=1
export CX_GRAPHICS_BACKEND=wined3d MESA_VK_WSI_DEBUG=sw
export WINEDLLOVERRIDES='dxgi,d3d11,d3d12,d3d12core=n,b' DXVK_CONFIG='dxgi.hideNvidiaGpu = False'
exec "$wine" --bottle "${CX_BOTTLE:-Steam}" --no-update --no-gui --ux-app "$here/wine-loader.sh" "$exe" "$@"
