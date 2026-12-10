#!/bin/bash
set -eu
export DYLD_LIBRARY_PATH="$SILICONWING_HOST_LIB:${DYLD_LIBRARY_PATH:-}"
# The bottle applies its graphics preferences after run.sh starts.
export CX_GRAPHICS_BACKEND=wined3d
export WINEDLLOVERRIDES="nvapi64=n,b;dxgi,d3d11,d3d12,d3d12core=n,b${WINEDLLOVERRIDES:+;$WINEDLLOVERRIDES}"
exec "${WINELOADER:?CrossOver did not supply WINELOADER}" "$@"
