#!/bin/bash
set -eu
export DYLD_LIBRARY_PATH="$SILICONWING_HOST_LIB:${DYLD_LIBRARY_PATH:-}"
exec "${WINELOADER:?CrossOver did not supply WINELOADER}" "$@"
