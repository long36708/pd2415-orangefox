#!/usr/bin/env bash
# Local OrangeFox build recipe, derived from the ROTHKO_Twrp CI workflow.
#
# Runs INSIDE the container. All inputs are self-contained in this repository
# ($BUILDER_DIR): pinned manifest, OrangeFox patches, offset checker, convert.sh.
# Deliberately does NOT sync sources or clean the worktree -- those belong to
# sync.sh and local-build.sh respectively.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
source "$HERE/lib/common.sh"

require_env FOX_TOP BUILDER_DIR DEVICE_TREE_DIR DEVICE_PATH MAKEFILE_NAME \
            DEVICE_NAME BUILD_TARGET ARTIFACTS_DIR CCACHE_DIR

TOP="$FOX_TOP"
BUILDER="$BUILDER_DIR"
DT="$TOP/$DEVICE_PATH"
PRODUCT="$TOP/out/target/product/$DEVICE_NAME"
PLATFORM_LZ4="$DT/prebuilt/vendor_ramdisk/platform.cpio.lz4"
BOOTCONFIG="$DT/prebuilt/vendor_ramdisk/bootconfig"
DTB_FALLBACK="$DT/prebuilt/dtb/pd2415.dtb"
LFS_OID=b8d6bf107e1618ee0c82df83b0f44a0b5a282cc07b21ce89183982641e7d3749
LFS_SIZE=50706112
PART_SIZE=134217728
AVB_SALT=aee087a5be3b982978c923f566a94613496b417f2af592639bc80d141e34dfe7
BUILD_JOBS="${BUILD_JOBS:-4}"

mkdir -p "$ARTIFACTS_DIR" "$CCACHE_DIR"

# ---- 1. OrangeFox setup patches (pinned manifest pins revisions, not patches) ----
apply_patch() {
  local target="$1" patch="$2"
  [[ -f "$patch" ]] || die "missing patch: $patch"
  if git -C "$target" apply --reverse --check "$patch" 2>/dev/null; then
    log "already applied: $(basename "$patch")"; return 0
  fi
  git -C "$target" apply --check "$patch" 2>/dev/null ||
    die "patch does not apply: $patch -> $target (pinned revision mismatch?)"
  git -C "$target" apply "$patch"
  log "applied: $(basename "$patch") -> $target"
}
# The 14.1-era patches only apply to the fox_14.1 build/make revision; on
# fox_16.0+ baselines SKIP_BUILD_PATCHES=1 (the 16.0 framework already carries
# what they provided, and the patch context no longer matches).
if [[ "${SKIP_BUILD_PATCHES:-0}" != "1" ]]; then
  apply_patch "$TOP/build/make"  "$BUILDER/patches/orangefox-build-make.patch"
  apply_patch "$TOP/vendor/twrp" "$BUILDER/patches/orangefox-vendor-twrp.patch"
  for marker in BUILD_BROKEN_PLUGIN_VALIDATION Fox_Before_Recovery_Image; do
    grep -qr "$marker" "$TOP/build/make" || die "build/make missing OrangeFox marker: $marker"
  done
  grep -q "orangefox_soong.mk" "$TOP/vendor/twrp/config/BoardConfigSoong.mk" ||
    die "vendor/twrp did not pick up orangefox_soong.mk"
  log "OrangeFox markers verified"
else
  log "SKIP_BUILD_PATCHES=1 — 16.0+ baseline, legacy OrangeFox patches skipped"
  # fox_16.0 upstream drift: bootable/recovery + lptools (TWRP lineage) call
  # fs_mgr_get_super_partition_name(int), but 16.0's fs_mgr exports only the
  # no-arg overload — recovery dies at link with CANNOT LINK and the device
  # falls back to the stock recovery. Exporting an int overload fixes the
  # relocation for everyone (the v-export stays for init/fastbootd/libsnapshot).
  FSMGR_CPP="$TOP/system/core/fs_mgr/fs_mgr.cpp"
  if [[ -f "$FSMGR_CPP" ]] && ! grep -q "fs_mgr_get_super_partition_name(int" "$FSMGR_CPP"; then
    cat >> "$FSMGR_CPP" <<'CPP'

// PD2415 local compat: TWRP-lineage recovery/lptools reference the legacy
// int-arg overload while fs_mgr 16.0 exports only the no-arg form. Forward to
// it — the super partition name does not depend on the slot on this device.
std::string fs_mgr_get_super_partition_name(int) {
    return fs_mgr_get_super_partition_name();
}
CPP
    log "fs_mgr int-arg compat overload appended (16.0 upstream drift fix)"
  fi
fi

# ---- 2. install device tree (read-only source, copied into the tree) ----
[[ -d "$DEVICE_TREE_DIR" ]] || die "device tree dir missing: $DEVICE_TREE_DIR"
mkdir -p "$DT"
# soong globs watch the device tree. Re-running rsync --delete or chmod on
# every build churns mtime/ctime and forces a ~70-minute full Android.bp
# re-analysis, which defeats incremental builds. Touch files only on change.
changes="$(rsync -a --delete --omit-dir-times --dry-run --itemize-changes \
  --exclude .git --exclude docs --exclude "/.device-tree-commit" \
  "$DEVICE_TREE_DIR/" "$DT/" 2>/dev/null || true)"
DEVICE_TREE_CHANGED=0
if [[ -n "$changes" ]]; then
  rsync -a --delete --omit-dir-times \
    --exclude .git --exclude docs --exclude "/.device-tree-commit" \
    "$DEVICE_TREE_DIR/" "$DT/"
  DEVICE_TREE_CHANGED=1
  log "device tree updated at $DT (full build path required)"
else
  log "device tree unchanged; skipping install (keeps soong globs warm)"
fi
find "$DT" -type f -name '*.sh' ! -perm -u+x -exec chmod +x {} +

# CI runs the device tree's own apply-patches.sh from the source root before
# compiling. This tree has no such script (no-op), but honour it if added later.
if [[ -f "$DT/apply-patches.sh" ]]; then
  (cd "$TOP" && sh "$DEVICE_PATH/apply-patches.sh")
  log "device tree apply-patches.sh executed"
fi

# ---- 3. LFS preflight: a 133-byte pointer would produce a broken image ----
# ---- 3. LFS preflight: a 133-byte pointer would produce a broken image ----
# With overrides/ applied the platform fragment is the official 17.2 blob
# (sha pinned in overrides/SHASUMS), which no longer matches the stock LFS
# oid — accept either the stock oid or the override sha, nothing else.
got_sha="$(sha256sum "$PLATFORM_LZ4" | cut -d' ' -f1)"
if [[ "$got_sha" == "$LFS_OID" ]]; then
  log "platform fragment: stock LFS object OK"
else
  ovr_sha="$(cd "$BUILDER/overrides" 2>/dev/null &&
    sha256sum prebuilt/vendor_ramdisk/platform.cpio.lz4 2>/dev/null | cut -d' ' -f1 || true)"
  if [[ -n "$ovr_sha" && "$got_sha" == "$ovr_sha" ]]; then
    log "platform fragment: 17.2 baseline override OK (stock LFS check skipped)"
  else
    die "platform fragment sha ${got_sha} matches neither stock LFS oid nor override; refusing to build"
  fi
fi

# ---- 4. boot offset validation, MUST run before compiling ----
bash "$BUILDER/scripts/check-boot-offsets.sh" "$DT/BoardConfig.mk"

# ---- 5. device dependencies (no-op on this tree) ----
# CI converts omni/twrp.dependencies then re-runs `repo sync`. PD2415 has
# neither file, so only sync when one actually exists: an unconditional
# `repo sync` touches project mtimes and would destroy the fast incremental path.
dep_found=0
for dep in omni twrp; do
  if [[ -f "$DT/$dep.dependencies" ]]; then
    (cd "$TOP" && bash "$BUILDER/scripts/convert.sh" "$DT/$dep.dependencies")
    (cd "$TOP" && repo sync -c -j"$BUILD_JOBS" --no-clone-bundle --no-tags)
    dep_found=1
    log "device dependencies synced from $dep.dependencies"
    break
  fi
done
[[ "$dep_found" == "0" ]] && log "no omni/twrp.dependencies; dependency sync skipped"

# ---- 6. build (CI-verified low-memory settings) ----
export ALLOW_MISSING_DEPENDENCIES=true
export FOX_BUILD_DEVICE="$DEVICE_NAME" FOX_AB_DEVICE=1 FOX_VIRTUAL_AB_DEVICE=1
export OF_FORCE_PREBUILT_KERNEL=1 OF_LOW_MEMORY_BUILD=1
export GOMEMLIMIT=3GiB GOGC=20 _JAVA_OPTIONS=-Xmx3g
# NOTE: AOSP 14's soong_ui launches soong_build via `env -i` with an EMPTY
# environment and has no GOMEMLIMIT plumbing (SOONG_GOMEMLIMIT is AOSP 16+).
# These vars constrain soong_ui itself, not soong_build. The latter peaks at
# ~16-17 GiB, so the container memory limit in local-build.sh is what matters.
export USE_CCACHE=1 CCACHE_EXEC=/usr/bin/ccache CCACHE_DIR="$CCACHE_DIR"
export CCACHE_COMPILERCHECK=content CCACHE_COMPRESS=true
# CI exports these so OrangeFox's own helpers and soong_ui agree on parallelism.
# Without OF_BUILD_JOBS some OrangeFox scripts fall back to a lower default, and
# SOONG_UI_NINJA_ARGS/NINJA_ARGS keep ninja's -j/-l in sync with the container.
export OF_BUILD_JOBS="$BUILD_JOBS"
export NINJA_ARGS="-j${BUILD_JOBS} -l${BUILD_JOBS}"
export SOONG_UI_NINJA_ARGS="$NINJA_ARGS"
ccache -M "${CCACHE_MAXSIZE:-8G}" >/dev/null
ccache -z >/dev/null

BUILD_LOG="$ARTIFACTS_DIR/orangefox-build.log"
: > "$BUILD_LOG"
cd "$TOP"
# envsetup.sh / lunch / get_build_var dereference unset variables (e.g.
# BUILD_VAR_CACHE_READY), so nounset must stay OFF for the whole build phase.
# Keeping `set -e` is enough: any real failure still aborts the script.
set +u
source build/envsetup.sh
lunch "${MAKEFILE_NAME}-eng"
# OrangeFox generates /tmp/<device>/fox_env.sh in printconfig(), not in lunch().
printconfig || true
fox_env="/tmp/${DEVICE_NAME}/fox_env.sh"
if [[ ! -f "$fox_env" ]]; then
  mkdir -p "$(dirname "$fox_env")"; export > "$fox_env"
  log "printconfig did not emit $fox_env; used current env as fallback"
fi
# ---- 6b. pick the build driver ----
# `make` runs soong_ui, which on AOSP 14 redoes a ~70-80 min full Android.bp
# analysis every single invocation (release_config_entrypoint.scl / glob shards
# are regenerated). When the tree is unchanged the main ninja file already
# encodes the complete graph, so call ninja directly and skip soong entirely.
# Set FAST_INCREMENTAL=0 (or FORCE_FULL_BUILD=1) to force the full path after
# changing sources, upgrading the OrangeFox base, or editing Android.bp.
# The file soong_ui itself feeds to ninja is the COMBINED one, which defines
# `pool highmem_pool` before subninja-ing build-<product>.ninja,
# build-<product>-package.ninja and soong/build.<product>.ninja. Pointing ninja
# at build-<product>.ninja alone fails with "unknown pool name 'highmem_pool'".
COMBINED_NINJA="$TOP/out/combined-${TARGET_PRODUCT}.ninja"
NINJA_BIN="$TOP/prebuilts/build-tools/linux-x86/bin/ninja"
[[ -x "$NINJA_BIN" ]] || NINJA_BIN="$(command -v ninja || true)"
if [[ "${FAST_INCREMENTAL:-1}" == "1" && "${FORCE_FULL_BUILD:-0}" != "1" ]] &&
   [[ "$DEVICE_TREE_CHANGED" == "0" && -f "$COMBINED_NINJA" && -n "$NINJA_BIN" ]]; then
  log "fast incremental: ninja -f $(basename "$COMBINED_NINJA") (skips soong re-analysis)"
  BUILD_CMD=("$NINJA_BIN" -f "$COMBINED_NINJA" -j"$BUILD_JOBS")
else
  log "full build path: make (regenerates soong + kati graph)"
  BUILD_CMD=(make -j"$BUILD_JOBS")
fi

# Mirrors the CI "Diagnose build failure" step so a local failure is actionable
# without scrolling through tens of thousands of parallel log lines.
diagnose_failure() {
  log "[1/5] build target results"
  grep -n -E '^(===== )?(BUILD )?TARGET' "$BUILD_LOG" 2>/dev/null | head -20 || true
  log "[2/5] ninja FAILED targets and failing commands"
  grep -n -A 12 '^FAILED' "$BUILD_LOG" 2>/dev/null | head -150 || true
  log "[3/5] common error keywords"
  grep -n -i -E 'error:|error [0-9]+|No such file or directory|No rule to make|exceed|too large|out of|undefined|not defined' \
    "$BUILD_LOG" 2>/dev/null | head -80 || true
  log "[4/5] vendor_boot related products"
  if [[ -d "$PRODUCT" ]]; then
    ls -la "$PRODUCT" 2>/dev/null | grep -E 'vendor_boot|ramdisk|recovery|dtb|kernel' || true
    log "partition size cap: BOARD_VENDOR_BOOTIMAGE_PARTITION_SIZE=$PART_SIZE"
  else
    log "(no product out dir: $PRODUCT)"
  fi
  log "[5/5] boot/vendor_boot config in BoardConfig.mk"
  grep -n -E 'PARTITION_SIZE|MKBOOTIMG|RAMDISK|RECOVERY|BOOT_HEADER|PREBUILT' \
    "$DT/BoardConfig.mk" 2>/dev/null || true
}

for target in $BUILD_TARGET; do
  log "BUILD TARGET: $target"
  if ! "${BUILD_CMD[@]}" "$target" 2>&1 | tee -a "$BUILD_LOG"; then
    diagnose_failure
    die "build target failed: $target"
  fi
  log "TARGET OK: $target"
done

# ---- 7. recovery payload verification ----
# This tree has no prebuilt/recovery_modules/, so skip the essential-module
# comparison. Route B's fragment size checks below are the real guard.
ROOT="$PRODUCT/recovery/root"
[[ -d "$ROOT" ]] || die "no recovery root at $ROOT"
for f in "$ROOT/ramdisk-files.txt" "$ROOT/ramdisk-files.sha256sum"; do
  [[ -f "$f" ]] || log "WARNING: missing $(basename "$f")"
done
if [[ -f "$BUILD_LOG" ]] && grep -q 'mkbootfs: cannot open directory' "$BUILD_LOG"; then
  log "WARNING: mkbootfs could not open vendor_ramdisk dir"
fi

# ---- 8. package vendor_boot: CI routes A/B/C, same priority ----
#   A) $DT/package-vendor-boot.sh  -> device tree assembles the image
#   B) prebuilt platform fragment  -> reassemble here (PD2415's route)
#   C) neither                     -> adopt the AOSP vendorbootimage output
FINAL="$ARTIFACTS_DIR/${DEVICE_NAME}-vendor-boot.img"
UNPACK="$TOP/system/tools/mkbootimg/unpack_bootimg.py"
MKBOOTIMG="$TOP/system/tools/mkbootimg/mkbootimg.py"
AVBTOOL="$TOP/external/avb/avbtool.py"
TESTKEY="$TOP/external/avb/test/data/testkey_rsa4096.pem"
for f in "$UNPACK" "$MKBOOTIMG" "$AVBTOOL" "$TESTKEY"; do
  [[ -f "$f" ]] || die "missing packaging tool/key: $f"
done

# SKIP_ROUTE_B=1 (fox_16.0+ baselines): the build system itself assembles a
# complete vendor_boot from prebuilt/platform (BOARD_MOVE_RECOVERY_RESOURCES +
# find-copy), sized within the partition. Reassembling it with the official
# platform fragment would exceed 128 MiB (fox recovery fragment is larger than
# the stock one). Adopt the built image after structural validation instead.
forced_built=0
[[ "${SKIP_ROUTE_B:-0}" == "1" ]] && forced_built=1

if [[ "$forced_built" == "0" && -f "$DT/package-vendor-boot.sh" ]]; then
  # ---- route A: the device tree owns assembly ----
  log "route A: device tree package-vendor-boot.sh"
  (cd "$TOP" && sh "$DEVICE_PATH/package-vendor-boot.sh" "$TOP" "$FINAL")
  [[ -f "$FINAL" ]] || die "package-vendor-boot.sh did not create $FINAL"
elif [[ "$forced_built" == "0" && -f "$PLATFORM_LZ4" ]]; then
  # ---- route B: reassemble from the official platform fragment ----
  [[ -f "$PRODUCT/vendor_boot.img" ]] || die "missing $PRODUCT/vendor_boot.img"
  log "route B: reassembling with prebuilt platform fragment"
WORK="$(mktemp -d "$ARTIFACTS_DIR/.vb.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
python3 "$UNPACK" --boot_img "$PRODUCT/vendor_boot.img" --out "$WORK/built" > "$WORK/built-info.txt"
RECOVERY_FRAGMENT="$WORK/built/vendor_ramdisk01"
[[ -f "$RECOVERY_FRAGMENT" ]] || die "built vendor_boot has no vendor_ramdisk01"
rec_size="$(stat -c '%s' "$RECOVERY_FRAGMENT")"
[[ "$rec_size" -ge 65536 ]] || die "recovery fragment is empty (${rec_size} bytes)"
DTB="$WORK/built/dtb"; [[ -f "$DTB" ]] || DTB="$DTB_FALLBACK"
[[ -f "$DTB" ]] || die "missing dtb"
KERNEL="$WORK/built/kernel"
if [[ ! -f "$KERNEL" ]]; then : > "$WORK/empty-kernel"; KERNEL="$WORK/empty-kernel"; fi

args=(
  --header_version 4 --pagesize 4096 --base 0x80000000
  --kernel_offset 0x00000000 --ramdisk_offset 0x24b00000
  --tags_offset 0x07c80000 --dtb_offset 0x07c80000
  --kernel "$KERNEL" --dtb "$DTB"
  --vendor_ramdisk "$PLATFORM_LZ4"
  --ramdisk_type RECOVERY --ramdisk_name recovery
  --vendor_ramdisk_fragment "$RECOVERY_FRAGMENT"
  --vendor_boot "$WORK/vendor_boot.preavb.img"
)
cmdline="$(sed -n 's/^vendor command line args: //p' "$WORK/built-info.txt" | head -1)"
[[ -n "$cmdline" ]] && args+=(--vendor_cmdline "$cmdline")
[[ -f "$BOOTCONFIG" ]] && args+=(--vendor_bootconfig "$BOOTCONFIG")
python3 "$MKBOOTIMG" "${args[@]}"
cp "$WORK/vendor_boot.preavb.img" "$WORK/vendor_boot.img"
# BL chain-verifies vendor_boot through the AVB footer's vbmeta. Proven on this
# device (expdb log): algorithm NONE is rejected outright
# ("vendor_boot_a: Error verifying vbmeta image: OK_NOT_SIGNED"), while a valid
# signature whose key simply doesn't match the chain's pinned key only warns
# on an unlocked bootloader (slot b boots exactly that way). So the footer MUST
# be signed — the AOSP test key stands in for the unavailable vivo release key.
python3 "$AVBTOOL" add_hash_footer \
  --image "$WORK/vendor_boot.img" --partition_size "$PART_SIZE" \
  --partition_name vendor_boot --hash_algorithm sha256 \
  --salt "$AVB_SALT" --algorithm SHA256_RSA4096 --key "$TESTKEY"
[[ "$(stat -c '%s' "$WORK/vendor_boot.img")" -eq "$PART_SIZE" ]] ||
  die "final image is not ${PART_SIZE} bytes"

python3 "$UNPACK" --boot_img "$WORK/vendor_boot.img" --out "$WORK/out" > "$WORK/out-info.txt"
grep -q '^vendor boot image header version: 4$' "$WORK/out-info.txt" || die "not vendor_boot v4"
if grep -q '^dtb size: 0$' "$WORK/out-info.txt"; then die "dtb segment empty"; fi
for frag in "$WORK/out"/vendor_ramdisk*; do
  sz="$(stat -c '%s' "$frag")"
  [[ "$sz" -ge 65536 ]] || die "$(basename "$frag") is empty (${sz} bytes)"
done
[[ -f "$WORK/out/vendor_ramdisk01" ]] || die "missing vendor_ramdisk01 in final image"
  install -m 0644 "$WORK/vendor_boot.img" "$FINAL"
else
  # ---- route C: adopt the AOSP output, but validate it first ----
  log "route C: adopting AOSP vendorbootimage output (vendor_ramdisk00 may be empty)"
  [[ -f "$PRODUCT/vendor_boot.img" ]] || die "vendorbootimage produced no vendor_boot.img"
  CWORK="$(mktemp -d "$ARTIFACTS_DIR/.vc.XXXXXX")"
  trap 'rm -rf "${CWORK:-}"' EXIT
  python3 "$UNPACK" --boot_img "$PRODUCT/vendor_boot.img" --out "$CWORK/o" > "$CWORK/i.txt"
  cat "$CWORK/i.txt"
  grep -q '^vendor boot image header version: 4$' "$CWORK/i.txt" ||
    die "AOSP output is not vendor_boot v4"
  grep -q '^dtb size: 0$' "$CWORK/i.txt" && die "AOSP output has an empty dtb segment"
  c_total=0
  for frag in "$CWORK/o"/vendor_ramdisk*; do
    [[ -e "$frag" ]] || continue
    c_total=$((c_total + $(stat -c '%s' "$frag")))
  done
  [[ "$c_total" -ge 65536 ]] ||
    die "AOSP vendor ramdisk fragments total ${c_total} bytes (empty cpio = recovery not packed)"
  install -m 0644 "$PRODUCT/vendor_boot.img" "$FINAL"
fi

# Use a basename: an absolute /artifacts/... path only exists inside the
# container and makes `sha256sum -c` fail on the host.
(cd "$ARTIFACTS_DIR" && sha256sum "$(basename "$FINAL")" > "$(basename "$FINAL").sha256")

# ---- 9. collect artifacts + build info ----
# CI wipes artifacts/ entirely. Locally we keep logs/build-info (useful across
# runs) but drop stale dated OrangeFox packages so old builds don't pile up and
# get mistaken for the current one.
rm -f "$ARTIFACTS_DIR"/OrangeFox-*.img "$ARTIFACTS_DIR"/OrangeFox-*.zip
# out/ is persistent locally, so $PRODUCT accumulates dated OrangeFox packages
# across days. Copy only the newest img + zip (this run's pair); CI never needs
# this because it always builds into an empty out/.
latest_img="$(ls -t "$PRODUCT"/OrangeFox-*.img 2>/dev/null | head -1 || true)"
[[ -n "$latest_img" ]] && cp -fp "$latest_img" "$ARTIFACTS_DIR/"
latest_zip="$(ls -t "$PRODUCT"/OrangeFox-*.zip 2>/dev/null | head -1 || true)"
if [[ -n "$latest_zip" ]]; then
  if unzip -Z1 "$latest_zip" 2>/dev/null | grep -qE '\.img$'; then
    cp -fp "$latest_zip" "$ARTIFACTS_DIR/"
  else
    log "WARNING: skipping $(basename "$latest_zip"): archive contains no .img (virtual-AB empty shell)"
  fi
fi
[[ -f "$PRODUCT/recovery.img" ]] && cp -fp "$PRODUCT/recovery.img" "$ARTIFACTS_DIR/"
cat > "$ARTIFACTS_DIR/build-info.md" <<EOF
Local OrangeFox build for ${DEVICE_NAME}.

- manifest: orangefox-fox_14.1-pinned.xml (662 projects)
- builder commit:   $(git -C "$BUILDER" rev-parse --short HEAD 2>/dev/null || echo uncommitted)
- device tree commit: ${DEVICE_TREE_COMMIT:-n/a}
- DEVICE_PATH:      ${DEVICE_PATH}
- MAKEFILE_NAME:    ${MAKEFILE_NAME}-eng
- BUILD_TARGET:     ${BUILD_TARGET}
- BUILD_JOBS:       ${BUILD_JOBS}
- GOMEMLIMIT/GOGC:  ${GOMEMLIMIT} / ${GOGC}
- recipe:           scripts/build-core.sh (this repository)
EOF
(cd "$ARTIFACTS_DIR" && sha256sum * > sha256sums.txt)
# CI reports ccache stats after every run; keep that visibility locally.
ccache -s 2>/dev/null | head -8 | tee -a "$BUILD_LOG" || true
log "DONE: $FINAL"
