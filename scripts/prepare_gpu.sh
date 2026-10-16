#!/bin/sh
# Compatibility entry point for the CLI Chrome setup.
set -eu
SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
exec sh "$SCRIPT_DIR/prepare_startup.sh" "$1" "$2" chrome-warp
