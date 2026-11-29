#!/usr/bin/env bash
# Prepare a build-ready device tree work copy WITHOUT writing to the old repo.
#
# The PD2415 device tree is read-only input. One of its prebuilts is a Git LFS
# pointer (133 bytes); git-lfs is not installed on the host and we must not run
# `git lfs pull` inside the old repo. Instead we copy the tree aside and fetch
# the real LFS object directly from the LFS batch API.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
source "$HERE/lib/common.sh"

SRC="${DEVICE_TREE_SOURCE:-$(cd "$(dirname "$0")/../.." 2>/dev/null && pwd)/PD2415}"
WORK="${DEVICE_TREE_WORK:-${TMPDIR:-/tmp}/pd2415-orangefox/device-tree-work}"
LFS_OID=b8d6bf107e1618ee0c82df83b0f44a0b5a282cc07b21ce89183982641e7d3749
LFS_SIZE=50706112
LFS_REL=prebuilt/vendor_ramdisk/platform.cpio.lz4
LFS_BATCH=https://github.com/long36708/PD2415.git/info/lfs/objects/batch
# GitHub's public LFS media endpoint needs no signed URL and supports Range
# resume, which is far more reliable here than the signed github-cloud href.
LFS_MEDIA_URL="https://media.githubusercontent.com/media/long36708/PD2415/main/$LFS_REL"
LFS_CACHE="${LFS_CACHE:-${TMPDIR:-/tmp}/pd2415-orangefox/lfs-cache/platform.cpio.lz4}"

lfs_valid() {
  local f="$1" size
  [[ -f "$f" ]] || return 1
  size="$(stat -f%z "$f" 2>/dev/null || stat -c '%s' "$f")"
  [[ "$size" -eq "$LFS_SIZE" ]] || return 1
  [[ "$(sha256sum "$f" | cut -d' ' -f1)" == "$LFS_OID" ]]
}

[[ -d "$SRC/.git" ]] || die "device tree source not a git repo: $SRC"
mkdir -p "$WORK"

# If the source repo ever points at a different LFS object, fail loudly rather
# than silently building with a stale platform fragment. v16 trees carry the
# platform fragment as a directory (no LFS pointer) — the missing file makes
# sed fail, and with pipefail that would silently kill the script.
src_oid="$(sed -n 's/^oid sha256://p' "$SRC/$LFS_REL" 2>/dev/null | head -1 || true)"
if [[ -n "$src_oid" && "$src_oid" != "$LFS_OID" ]]; then
  die "device tree LFS oid changed ($src_oid); update LFS_OID/LFS_SIZE in this script and in scripts/local-build.sh"
fi

log "syncing read-only device tree into work copy: $WORK"
# Exclude the LFS path: the source holds a 133-byte pointer and would overwrite
# the materialized object on every run, forcing a 50 MiB re-download each time.
rsync -a --delete --omit-dir-times --exclude .git --exclude docs \
  --exclude "/$LFS_REL" --exclude "/.device-tree-commit" \
  "$SRC/" "$WORK/"
# Keep script modes stable in the work copy. If the source has 644 .sh files,
# build-core.sh would chmod them in /fox on every run, producing a permission
# diff (and therefore a soong glob invalidation) on every subsequent rsync.
find "$WORK" -type f -name '*.sh' ! -perm -u+x -exec chmod +x {} +

TARGET="$WORK/$LFS_REL"
if [[ ! -f "$SRC/$LFS_REL" ]]; then
  # v16-style tree: the platform fragment is a real directory (prebuilt/
  # platform) and overrides/ supplies the dtb + platform cpio for route B.
  # There is no LFS pointer to materialize.
  log "source tree has no LFS pointer; skipping LFS materialization"
elif lfs_valid "$TARGET"; then
  log "LFS object already materialized in work copy"
elif lfs_valid "$LFS_CACHE"; then
  mkdir -p "$(dirname "$TARGET")"
  cp "$LFS_CACHE" "$TARGET"
  log "restored LFS object from cache: $LFS_CACHE"
else
  mkdir -p "$(dirname "$TARGET")" "$(dirname "$LFS_CACHE")"
  partial="$LFS_CACHE.part"
  log "fetching LFS object ($LFS_SIZE bytes, resumable)"
  got=0
  for attempt in 1 2 3 4 5 6 7 8; do
    url="$LFS_MEDIA_URL"
    if [[ "$attempt" -gt 4 ]]; then
      # Fall back to the signed batch-API href after repeated media failures.
      response="$(curl -sS --fail --max-time 90 -X POST \
        -H 'Accept: application/vnd.git-lfs+json' \
        -H 'Content-Type: application/vnd.git-lfs+json' \
        -d "{\"operation\":\"download\",\"transfers\":[\"basic\"],\"objects\":[{\"oid\":\"$LFS_OID\",\"size\":$LFS_SIZE}]}" \
        "$LFS_BATCH" 2>/dev/null || true)"
      signed="$(python3 -I -c "
import json, sys
try:
    d = json.load(sys.stdin)
    print(d['objects'][0].get('actions', {}).get('download', {}).get('href') or '')
except Exception:
    print('')
" <<< "$response")"
      [[ -n "$signed" ]] || { sleep 5; continue; }
      url="$signed"
    fi
    if curl -sS --fail -L -C - \
        --retry 3 --retry-delay 5 --retry-all-errors \
        --connect-timeout 30 --max-time 1200 \
        -o "$partial" "$url" 2>&1; then
      if lfs_valid "$partial"; then got=1; break; fi
    fi
    log "download attempt ${attempt} incomplete ($(stat -f%z "$partial" 2>/dev/null || echo 0) bytes), resuming"
    sleep 5
  done
  [[ "$got" -eq 1 ]] || die "could not download LFS object after 8 attempts; partial at $partial"
  mv "$partial" "$LFS_CACHE"
  cp "$LFS_CACHE" "$TARGET"
  log "cached LFS object at $LFS_CACHE"
fi

# Only assert the stock LFS oid when the source actually carries the pointer
# (14.1-style trees). v16 trees skip this branch entirely; their platform blob
# comes from overrides/ and is validated against overrides/SHASUMS instead.
if [[ -f "$SRC/$LFS_REL" ]]; then
  assert_lfs_object "$TARGET" "$LFS_OID" "$LFS_SIZE"
fi

# Apply baseline overrides AFTER the stock LFS check: the official 17.2 firmware
# update replaced the vendor_boot platform fragment and dtb, and the stock
# prebuilts in PD2415 are from 16.1.12.28. Files here mirror the device tree
# layout; SHASUMS pins their content. These blobs come from the user's own
# device (dumped from the official slot b partition), not from the old repo.
OVR="${OVERRIDES_DIR:-$(cd "$HERE/.." && pwd)/overrides}"
if [[ -f "$OVR/SHASUMS" ]]; then
  # SHASUMS is committed but the firmware blobs it pins are not (they come from
  # the user's own device and are not redistributable). A fresh clone has the
  # SHASUMS file but no blobs — treat that as "overrides not installed" rather
  # than failing, so a public checkout still builds with the stock LFS object.
  missing=0
  while read -r sum file; do
    [[ -f "$OVR/$file" ]] || missing=$((missing+1))
  done < "$OVR/SHASUMS"
  if [[ "$missing" -eq 0 ]]; then
    (cd "$OVR" && sha256sum --check --strict SHASUMS)
    rsync -a "$OVR/" "$WORK/"
    log "applied 17.2 baseline overrides: platform fragment + dtb"
  else
    log "overrides/ has SHASUMS but $missing firmware blob(s) missing — skipping (see README to obtain them)"
  fi
fi

# Record the source commit (read-only) so build-info.md stays meaningful even
# though the work copy has no .git directory.
commit="$(git -C "$SRC" rev-parse HEAD)"
if [[ ! -f "$WORK/.device-tree-commit" ]] ||
   [[ "$(cat "$WORK/.device-tree-commit")" != "$commit" ]]; then
  printf '%s\n' "$commit" > "$WORK/.device-tree-commit"
fi
log "device tree ready: $WORK (commit $commit)"
