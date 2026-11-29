#!/usr/bin/env bash
# One-time OrangeFox 14.1 source sync. Run INSIDE the container.
# Re-run only when intentionally upgrading the OrangeFox baseline.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
source "$HERE/lib/common.sh"
require_env FOX_TOP BUILDER_DIR

BRANCH="${MANIFEST_BRANCH:-14.1}"
AOSP_MIRROR="${AOSP_MIRROR:-https://mirrors.ustc.edu.cn/aosp}"
# `repo init` clones the repo tool itself from gerrit.googlesource.com by
# default, which is unreliable here. TUNA mirrors it.
REPO_MIRROR="${REPO_MIRROR:-https://mirrors.tuna.tsinghua.edu.cn/git/git-repo}"

# SYNC_MODE=pinned (default): our sha256-pinned manifest, reproducible.
# SYNC_MODE=manifest-branch: from fox_16.0 on, OrangeFox dropped the minimal-
# manifest + patch flow; the official OrangeFox/Manifest repo carries a full
# per-branch manifest (this is exactly how the dash MT6991 tree is built).
SYNC_MODE="${SYNC_MODE:-pinned}"

if [[ "$SYNC_MODE" == "manifest-branch" ]]; then
  MANIFEST_URL="${MANIFEST_URL:-https://gitlab.com/OrangeFox/Manifest.git}"
  recover_bad_projects() {
    local log="$1" paths
    [[ -f "$log" ]] || return 0
    paths="$(grep -oE 'OrangeFox/[^ ]+/\.git' "$log" \
              | sed -E 's#^OrangeFox/##; s#/\.git$##' | sort -u)"
    if [[ -z "$paths" ]]; then
      paths="$(sed -n '/Failing repos/,/^$/p' "$log" | grep -vE 'Failing repos|^$' | tr -d ':' | sort -u)"
    fi
    [[ -z "$paths" ]] && return 0
    for p in $paths; do
      log "purging bad project: $p"
      rm -rf "$FOX_TOP/$p" "$FOX_TOP/.repo/projects/$p.git" "$FOX_TOP/.repo/project-objects/$p.git"
    done
  }
  mkdir -p "$FOX_TOP"
  cd "$FOX_TOP"
  git config --global protocol.file.allow always
  git config --global http.lowSpeedLimit 1
  git config --global http.lowSpeedTime 600
  git config --global http.version HTTP/1.1
  git config --global http.postBuffer 524288000
  git config --global url."git@github.com:".insteadOf "https://github.com/"
  if [[ -d .repo ]]; then
    current="$(git -C .repo/manifests remote get-url origin 2>/dev/null || true)"
    case "$current" in
      *OrangeFox/Manifest*) ;; # same source; keep resuming
      *) log "stale manifest remote ($current); re-initializing .repo"; rm -rf .repo ;;
    esac
  fi
  if [[ ! -d .repo ]]; then
    repo init --depth=1 --repo-url="${REPO_MIRROR}" \
      -u "$MANIFEST_URL" -b "fox_${BRANCH}" -m default.xml
    python3 - "$AOSP_MIRROR" <<'PY'
import pathlib, sys
p = pathlib.Path('.repo/manifests/default.xml')
xml = p.read_text()
old = 'https://android.googlesource.com'
if old in xml:
    p.write_text(xml.replace(old, sys.argv[1]))
    print('rewrote aosp fetch base ->', sys.argv[1])
PY
  fi
  ok=0
  for attempt in 1 2 3 4; do
    if repo sync -c -j4 --retry-fetches=3 --no-clone-bundle --no-tags --optimized-fetch \
         2>&1 | tee /tmp/repo-sync.log; then ok=1; break; fi
    log "sync attempt ${attempt} failed, recovering bad projects"
    recover_bad_projects /tmp/repo-sync.log
    sleep 5
  done
  [[ "$ok" -eq 1 ]] || die "repo sync failed after 4 attempts; see /tmp/repo-sync.log"
  log "manifest-branch sync complete for fox_${BRANCH}"
  exit 0
fi

PINNED="$BUILDER_DIR/manifests/orangefox-fox_${BRANCH}-pinned.xml"
[[ -f "$PINNED" ]] || die "missing pinned manifest: $PINNED (use SYNC_MODE=sync-script for this branch)"
(cd "$(dirname "$PINNED")" && sha256sum --check --strict "$(basename "$PINNED").sha256")

# The manifest repo must outlive `repo init`: `repo sync` keeps fetching from it.
# Keep it inside the persistent source volume instead of a temp dir.
MANIFEST_REPO="${MANIFEST_REPO:-$FOX_TOP/.pinned-manifest}"

mkdir -p "$FOX_TOP"
cd "$FOX_TOP"

# A previous failed run may have left .repo pointing at a now-deleted temp
# manifest. Re-initializing is safe at this point (no projects synced yet).
if [[ -d .repo ]]; then
  current="$(git -C .repo/manifests remote get-url origin 2>/dev/null || true)"
  if [[ "$current" != "file://${MANIFEST_REPO}" ]]; then
    log "stale manifest remote ($current); re-initializing .repo"
    rm -rf .repo
  fi
fi

if [[ ! -d .repo ]]; then
  mkdir -p "$MANIFEST_REPO"
  git -C "$MANIFEST_REPO" init --initial-branch=main --quiet
  git -C "$MANIFEST_REPO" config user.name "OrangeFox Local"
  git -C "$MANIFEST_REPO" config user.email "orangefox-local@localhost"
  cp "$PINNED" "$MANIFEST_REPO/default.xml"
  git -C "$MANIFEST_REPO" add default.xml
  git -C "$MANIFEST_REPO" diff --cached --quiet ||
    git -C "$MANIFEST_REPO" commit --quiet -m "Pinned OrangeFox ${BRANCH} manifest"
  git config --global protocol.file.allow always
  git config --global http.lowSpeedLimit 1
  git config --global http.lowSpeedTime 600
  git config --global http.version HTTP/1.1
  git config --global http.postBuffer 524288000
  # GitHub HTTPS is slow/unstable on this network; SSH is authenticated.
  git config --global url."git@github.com:".insteadOf "https://github.com/"
  repo init --depth=1 \
    --repo-url="${REPO_MIRROR}" \
    -u "file://${MANIFEST_REPO}" -b main -m default.xml
  # AOSP projects come from the USTC mirror.
  python3 - "$AOSP_MIRROR" <<'PY'
import pathlib, sys
p = pathlib.Path('.repo/manifests/default.xml')
xml = p.read_text()
old = 'https://android.googlesource.com'
if old in xml:
    p.write_text(xml.replace(old, sys.argv[1]))
    print('rewrote aosp fetch base ->', sys.argv[1])
PY
fi

recover_bad_projects() {
  local log="$1" paths
  [[ -f "$log" ]] || return 0
  paths="$(grep -oE "$FOX_TOP/[^ ]+/\.git" "$log" | sed -E "s#^$FOX_TOP/##; s#/\.git\$##" | sort -u)"
  if [[ -z "$paths" ]]; then
    paths="$(sed -n '/Failing repos/,/^$/p' "$log" | grep -vE 'Failing repos|^$' | tr -d ':' | sort -u)"
  fi
  [[ -z "$paths" ]] && return 0
  for p in $paths; do
    log "purging bad project: $p"
    rm -rf "$FOX_TOP/$p" "$FOX_TOP/.repo/projects/$p.git" "$FOX_TOP/.repo/project-objects/$p.git"
  done
}

ok=0
for attempt in 1 2 3 4; do
  if repo sync -c -j4 --retry-fetches=3 --no-clone-bundle --no-tags --optimized-fetch \
       2>&1 | tee /tmp/repo-sync.log; then ok=1; break; fi
  log "sync attempt ${attempt} failed, recovering bad projects"
  recover_bad_projects /tmp/repo-sync.log
  sleep 5
done
[[ "$ok" -eq 1 ]] || die "repo sync failed after 4 attempts; see /tmp/repo-sync.log"
log "sync complete: $(grep -c '<project ' "$PINNED") pinned projects"
