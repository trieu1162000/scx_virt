#!/usr/bin/env bash
# Build the upstream scx_layered baseline used by the evaluation.
#
# The clone is a local build dependency and is ignored by git. The pinned
# commit is the one used for the reported measurements (scx v1.1.5).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
DEST=${SCX_VENDOR_DIR:-$ROOT/third_party/scx}
REF=${SCX_REF:-4df025e63d5005306ac78443f9ed2230d1d4e502}

if [[ ! -d "$DEST/.git" ]]; then
	mkdir -p "$(dirname "$DEST")"
	git init -q "$DEST"
	git -C "$DEST" remote add origin https://github.com/sched-ext/scx.git
fi
if ! git -C "$DEST" cat-file -e "$REF^{commit}" 2>/dev/null; then
	git -C "$DEST" fetch --depth 1 origin "$REF"
fi
git -C "$DEST" checkout -q --detach "$REF"
git -C "$DEST" rev-parse HEAD

if ! command -v rustfmt >/dev/null 2>&1; then
	echo "rustfmt not found; install rustfmt or add its directory to PATH" >&2
	exit 1
fi
(cd "$DEST" && cargo build --release -p scx_layered)
ls -l "$DEST/target/release/scx_layered"
