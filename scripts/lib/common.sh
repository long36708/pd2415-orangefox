#!/usr/bin/env bash
# Shared helpers for the local build scripts. Sourced, never executed directly.
set -euo pipefail

log()  { printf '[%s] %s\n' "$(date '+%H:%M:%S')" "$*"; }
die()  { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

require_env() {
  local v
  for v in "$@"; do
    [[ -n "${!v:-}" ]] || die "missing required env var: $v"
  done
}

# Verify a Git LFS object is materialized (not a 133-byte pointer).
# Args: <path> <expected sha256 hex> <expected size bytes>
assert_lfs_object() {
  local path="$1" oid="$2" size="$3" got_oid got_size
  [[ -f "$path" ]] || die "LFS object missing: $path"
  got_size="$(stat -c '%s' "$path" 2>/dev/null || stat -f%z "$path")"
  [[ "$got_size" -ge 1048576 ]] ||
    die "LFS pointer not materialized: $path is only ${got_size} bytes; run: brew install git-lfs && git lfs pull"
  [[ "$got_size" -eq "$size" ]] ||
    die "LFS size mismatch: $path is ${got_size}, expected ${size}"
  got_oid="$(sha256sum "$path" | cut -d' ' -f1)"
  [[ "$got_oid" == "$oid" ]] ||
    die "LFS sha256 mismatch: $path is ${got_oid}, expected ${oid}"
  log "LFS OK: $path (${got_size} bytes)"
}
