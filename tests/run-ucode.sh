#!/bin/sh
# SPDX-License-Identifier: GPL-3.0
# Run Z_bett ucode backend unit tests locally (if ucode is installed) or on an
# OpenWrt router via SSH (ROUTER=root@10.0.0.1 sh tests/run-ucode.sh).
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)

if [ -n "${ROUTER:-}" ]; then
	SSH_BIN=${SSH:-ssh}
	TMPDIR="/tmp/bettbox-ucode-tests.$$"
	tar -C "$ROOT" -cf - tests/ucode bettbox/files/usr/libexec/bettbox | \
		"$SSH_BIN" "$ROUTER" "mkdir -p '$TMPDIR' && tar -C '$TMPDIR' -xf -"
	rc=0
	"$SSH_BIN" "$ROUTER" "
		set -e
		trap 'rm -rf \"$TMPDIR\"' EXIT
		for t in '$TMPDIR'/tests/ucode/test_*.uc; do
			ucode \"\$t\"
		done
	" || rc=$?
	exit "$rc"
fi

UCODE_BIN=${UCODE:-$(command -v ucode 2>/dev/null || true)}
if [ -z "$UCODE_BIN" ] || [ ! -x "$UCODE_BIN" ]; then
	echo "ucode not found locally. Install ucode, set UCODE=/path/to/ucode, or run:" >&2
	echo "  ROUTER=root@10.0.0.1 sh tests/run-ucode.sh" >&2
	exit 1
fi

for t in "$ROOT"/tests/ucode/test_*.uc; do
	"$UCODE_BIN" "$t"
done
