#!/usr/bin/env bash
# Host-side orchestrator for local incremental builds.
# Usage: local-build.sh [--clean|--sync|--shell|--parity]
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
BUILDER="$(cd "$HERE/.." && pwd)"
source "$HERE/lib/common.sh"

# Host-side paths: override with env vars. Defaults assume this toolkit is
# cloned as a sibling of the PD2415 device-tree checkout (see README).
DEVICE_TREE_SOURCE="${DEVICE_TREE_SOURCE:-$(cd "$HERE/../.." 2>/dev/null && pwd)/PD2415}"
# prepare-device-tree.sh (host-side) reads DEVICE_TREE_WORK; build-core.sh
# (container-side) reads DEVICE_TREE. Both must be passed explicitly.
WORK_ROOT="${WORK_ROOT:-${TMPDIR:-/tmp}/pd2415-orangefox}"
DEVICE_TREE_WORK="${DEVICE_TREE_WORK:-$WORK_ROOT/device-tree-work}"
DEVICE_TREE="${DEVICE_TREE:-$DEVICE_TREE_WORK}"
ARTIFACTS="${ARTIFACTS:-$WORK_ROOT/artifacts}"
IMAGE="${IMAGE:-ofox-build:14.1}"
# Named volumes are parameterized so baselines can coexist (e.g. the 14.1 tree
# in ofox-src while a fox_16.0 tree syncs into ofox-src16).
SRC_VOL="${SRC_VOL:-ofox-src}"
OUT_VOL="${OUT_VOL:-ofox-out}"
CCACHE_VOL="${CCACHE_VOL:-ofox-ccache}"
# Baseline branch: 14.1 uses the pinned manifest; fox_16.0 uses SYNC_MODE=
# sync-script (the official orangefox_sync.sh + matching patch-manifest diff).
MANIFEST_BRANCH="${MANIFEST_BRANCH:-14.1}"
SYNC_MODE="${SYNC_MODE:-pinned}"
# 14.1: twrp_PD2415-ap2a makefile + 14.1 patches. 16.0: fox_pd2415-bp2a,
# patches skipped, decryption overlay assembled from the official fragment.
MAKEFILE_NAME="${MAKEFILE_NAME:-twrp_PD2415-ap2a}"
SKIP_BUILD_PATCHES="${SKIP_BUILD_PATCHES:-0}"
SKIP_ROUTE_B="${SKIP_ROUTE_B:-0}"
# AOSP 14's soong_ui starts soong_build via `env -i` with NO memlimit plumbing,
# and the container's cgroup swap is not used by Docker Desktop here. soong_build
# peaks around 16-17 GiB during full-tree Android.bp analysis, so 16g OOMs.
# The Docker VM has 22 GiB RAM + 48 GiB swap, enough for a 20 GiB container.
VM_MEMORY="${VM_MEMORY:-20g}"
# CI uses -j4 because its runner has 4 vCPUs. This Mac has 8 and 20 GiB of
# container memory; the full tree has ~27057 ninja targets, so -j8 roughly
# halves a cold build. `out/` is persistent, so changing this never loses work.
BUILD_JOBS="${BUILD_JOBS:-8}"
MODE="${1:-build}"

[[ -d "$DEVICE_TREE_SOURCE/.git" ]] || die "device tree source not found: $DEVICE_TREE_SOURCE"

case "$MODE" in
  --parity)
    bash "$HERE/check-ci-parity.sh"
    exit 0
    ;;
  --help|-h)
    cat <<'EOF'
Usage: local-build.sh [--sync|--clean|--shell|--parity]

  (no args)   rsync device tree -> incremental build -> artifacts/
  --sync      one-time repo sync of the OrangeFox 14.1 pinned tree
  --clean     recreate only the out/ volume; source and ccache are kept
  --shell     interactive shell inside the build container
  --parity    compare local recipe constants with the CI workflow snapshot
EOF
    exit 0
    ;;
  build|--sync|--clean|--shell) ;;
  *) die "usage: $0 [--sync|--clean|--shell|--parity]" ;;
esac

docker info >/dev/null 2>&1 || die "Docker daemon not running; run: open -a Docker"
mkdir -p "$ARTIFACTS"

# Build a work copy from the read-only device tree and materialize its LFS
# object there. The old PD2415 repo is never written to.
DEVICE_TREE_SOURCE="$DEVICE_TREE_SOURCE" DEVICE_TREE_WORK="$DEVICE_TREE_WORK" \
  bash "$HERE/prepare-device-tree.sh"
DEVICE_TREE_COMMIT="$(git -C "$DEVICE_TREE_SOURCE" rev-parse HEAD)"

COMMON_RUN=(
  --rm
  --memory "$VM_MEMORY"
  --cpus 8
  --ulimit nofile=1048576:1048576
  --shm-size=2g
  -v "$SRC_VOL":/fox
  -v "$OUT_VOL":/fox/out
  -v "$CCACHE_VOL":/ccache
  -v "$BUILDER:/builder:ro"
  -v "$DEVICE_TREE:/device-tree:ro"
  -v "$ARTIFACTS:/artifacts"
  -e FOX_TOP=/fox
  -e BUILDER_DIR=/builder
  -e DEVICE_TREE_DIR=/device-tree
  -e DEVICE_PATH=device/VIVO/PD2415
  # AOSP 14/16 lunch require <product>-<release>-<variant>. 14.1 uses the
  # twrp_PD2415-ap2a makefile; 16.0 uses fox_pd2415-bp2a (bp2a = the 16.0
  # release config in build/release/release_configs/).
  -e MAKEFILE_NAME="$MAKEFILE_NAME"
  -e DEVICE_NAME=PD2415
  -e BUILD_TARGET=vendorbootimage
  -e ARTIFACTS_DIR=/artifacts
  -e CCACHE_DIR=/ccache
  -e MANIFEST_BRANCH="$MANIFEST_BRANCH"
  -e SKIP_BUILD_PATCHES="$SKIP_BUILD_PATCHES"
  -e SKIP_ROUTE_B="$SKIP_ROUTE_B"
  -e BUILD_JOBS="$BUILD_JOBS"
  -e DEVICE_TREE_COMMIT="$DEVICE_TREE_COMMIT"
)

case "$MODE" in
  --sync)
    docker volume create "$SRC_VOL" >/dev/null
    docker volume create "$OUT_VOL" >/dev/null
    docker volume create "$CCACHE_VOL" >/dev/null
    # sync.sh rewrites GitHub remotes to SSH, so the container needs the host's
    # key and known_hosts (read-only). BUILD_UID must match the host UID.
    # Fixed name so an interrupted sync can be cleaned up with:
    #   docker rm -f ofox-sync
    docker rm -f ofox-sync >/dev/null 2>&1 || true
    docker run --name ofox-sync "${COMMON_RUN[@]}" \
      -v "$HOME/.ssh:/home/build/.ssh:ro" \
      -e SYNC_MODE="$SYNC_MODE" \
      -e SYNC_REVISION="${SYNC_REVISION:-}" \
      -e GIT_SSH_COMMAND='ssh -o StrictHostKeyChecking=yes -o UserKnownHostsFile=/home/build/.ssh/known_hosts' \
      -w /fox "$IMAGE" bash /builder/scripts/sync.sh
    ;;
  --clean)
    docker volume rm "$OUT_VOL" >/dev/null 2>&1 || true
    docker volume create "$OUT_VOL" >/dev/null
    log "out/ volume recreated; source and ccache kept"
    ;;
  --shell)
    docker run "${COMMON_RUN[@]}" -it -w /fox "$IMAGE" bash
    ;;
  build)
    docker run "${COMMON_RUN[@]}" -w /fox "$IMAGE" bash /builder/scripts/build-core.sh
    log "artifacts: $ARTIFACTS"
    ls -lh "$ARTIFACTS"
    ;;
  *) die "usage: $0 [--sync|--clean|--shell|--parity]" ;;
esac
