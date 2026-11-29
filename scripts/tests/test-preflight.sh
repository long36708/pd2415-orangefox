#!/usr/bin/env bash
# Regression test for the three cheap preflight guards.
# Run on the macOS host (no Docker needed).
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
source "$HERE/test-helpers.sh"
source "$REPO/scripts/lib/common.sh"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT

# 1) An overflowing base+offset must be rejected before any compilation.
cat > "$TMP/overflow.mk" <<'EOF'
BOARD_KERNEL_BASE := 0x80000000
BOARD_MKBOOTIMG_ARGS := --header_version 4 --ramdisk_offset 0xa4d00000
EOF
assert_status 1 bash "$REPO/scripts/check-boot-offsets.sh" "$TMP/overflow.mk"

# 2) The real device tree BoardConfig must pass.
assert_status 0 bash "$REPO/scripts/check-boot-offsets.sh" \
  /Users/longmo/code/PD2415/BoardConfig.mk

# 3) A 133-byte Git LFS pointer must be rejected.
# assert_lfs_object calls die -> exit 1, so run it in a subshell or the whole
# test script would exit with it.
printf 'version https://git-lfs.github.com/spec/v1\noid sha256:deadbeef\nsize 1\n' > "$TMP/ptr"
set +e; ( assert_lfs_object "$TMP/ptr" deadbeef 50706112 ) >/dev/null 2>&1; s=$?; set -e
assert_eq "$s" "1" "LFS pointer rejected"

# 4) A materialized object with a matching digest must pass.
head -c 1048576 /dev/urandom > "$TMP/real"
real_oid="$(sha256sum "$TMP/real" | cut -d' ' -f1)"
set +e; ( assert_lfs_object "$TMP/real" "$real_oid" 1048576 ) >/dev/null 2>&1; s=$?; set -e
assert_eq "$s" "0" "real LFS object accepted"

# 5) Parity checker must run against the checked-in CI snapshot without error.
assert_status 0 bash "$REPO/scripts/check-ci-parity.sh"

summary
