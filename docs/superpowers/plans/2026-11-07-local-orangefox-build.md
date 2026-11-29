# PD2415 OrangeFox 本地增量构建 Implementation Plan


> **阅读提示**：本文是 2026-11-07 的实施计划记录，文中 `/Users/longmo/...` 为作者开发机历史路径，非使用说明。其他人构建请以根目录 `README.md` 为准。
> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 让 PD2415 OrangeFox 日常构建在本机 Docker 内增量完成（5–20 min），全部工具放在一个**全新的本地仓库**，不改动任何既有仓库。

**Architecture:** 源码树、`out/`、`ccache` 放在 Docker VM 内的 ext4 命名卷（绝不 bind mount 到 macOS 宿主）；`scripts/build-core.sh` 是本地构建配方，自包含在新仓库里。一次性 `repo sync` 后永久保留源码，日常只 rsync 设备树。

**Tech Stack:** Docker Desktop 28.3.2 (macOS/x86_64)、Ubuntu 24.04 容器、OpenJDK 17、Android `repo` / Soong / Ninja、Bash、git-lfs、OrangeFox 14.1 pinned manifest。

**设计依据：** 同仓库 `docs/superpowers/specs/2026-11-07-local-orangefox-build-design.md`。

> ## ⚠️ 约束修订（2026-11-07，用户二次确认，优先级高于以下原文）
>
> 用户要求：**本地新建一个仓库，不要影响旧仓库**。因此：
>
> 1. **两个旧仓库都完全不动**：`/Users/longmo/code/PD2415`（设备树，只读输入）和 `long36708/ROTHKO_Twrp`（GitHub Actions，保持原样继续做发版/回归）。不 clone 到固定路径、不建分支、不改 workflow、不 commit、不 push。
> 2. 所有本地构建资产落在新仓库 **`/Users/longmo/code/pd2415-local-build`**（已 `git init`，纯本地、无 remote、未 commit）。
> 3. 原决策「CI 与本地共用一份 `build-core.sh`」**作废**。改为：新仓库**自包含**（pinned manifest、2 个补丁、`check-boot-offsets.sh`、`convert.sh` 都是副本），CI workflow 只读快照存于 `reference/Recovery Build.yml.snapshot`，用 `scripts/check-ci-parity.sh` 让配方漂移可见（只警告，不阻断）。
> 4. **Task 1、Task 3、Task 5 已废弃**（它们要求克隆/修改 CI 仓库）。其余 Task 的代码已在新仓库落地，路径由 `ROTHKO_Twrp` 映射为 `pd2415-local-build`；下文保留它们作为脚本内容的说明与验收清单。
> 5. 新仓库实际目录结构与下方 File Structure 表的差异见仓库 `README.md`；以 `README.md` 和实际文件为准。
> 6. **实施期调整（2026-11-07）**：新增 `scripts/prepare-device-tree.sh`，把 `PD2415` 只读 rsync 到 `/Users/longmo/twrp/device-tree-work` 并用 **LFS batch API** 下载真实对象到工作副本 —— 不需要 git-lfs、不写旧仓库。`DEVICE_TREE` 默认值随之改为工作副本，源 commit 通过 `DEVICE_TREE_COMMIT` 环境变量传入 `build-info.md`。`--sync` 会只读挂载宿主 `~/.ssh`（镜像加 `openssh-client`，`BUILD_UID=$(id -u)`），供 `sync.sh` 的 GitHub SSH 改写使用。下方 Task 8 / 10 中「`git lfs pull`」等措辞均以此条为准。
>
> 7. **实施期修复（2026-11-07，第二轮）**：镜像去掉 sudo 并 chown `/fox`、`/ccache`；`prepare-device-tree.sh` 用 `media.githubusercontent.com` + 断点续传 + `lfs-cache` 缓存，且 rsync 排除 LFS 路径；`sync.sh` 加清华 `--repo-url`、manifest 仓库常驻 `/fox/.pinned-manifest`；`--sync` 容器命名 `ofox-sync`。这些都已写入实际脚本，下方 Task 7/8/6 的代码块作为历史草稿，以脚本为准。
>
> **提交策略**：本计划**不自动 `git commit` / `git push`**。新仓库已 `git init` 但未 commit，提交时机由用户决定。

---

## File Structure（按新约束修订）

只在一个新仓库里工作；旧仓库仅作为只读输入 / 只读参考：

| 仓库 | 路径 | 本计划对它做什么 |
|---|---|---|
| **新仓库（本仓库）** | `/Users/longmo/code/pd2415-local-build` | 全部新增文件；`git init`，无 remote，未 commit |
| 设备树（旧） | `/Users/longmo/code/PD2415` | **只读** bind mount 到 `/device-tree`，不写入、不建分支 |
| CI（旧） | `long36708/ROTHKO_Twrp` | **完全不碰**；只读快照放在 `reference/` |

新仓库实际文件（已落地）：

| 文件 | 职责 |
|---|---|
| `Dockerfile` | Ubuntu 24.04 + JDK17 构建镜像 |
| `scripts/lib/common.sh` | `log` / `die` / `require_env` / `assert_lfs_object` |
| `scripts/build-core.sh` | 容器内构建配方（补丁→装树→偏移校验→编译→自检→路线 B 打包→收产物） |
| `scripts/sync.sh` | 一次性 pinned manifest 同步（镜像改写 + 重试 + 坏项目清理） |
| `scripts/local-build.sh` | 宿主侧编排（`--sync` / `--clean` / `--shell` / `--parity`） |
| `scripts/check-boot-offsets.sh` | 编译前偏移静态校验（CI 副本） |
| `scripts/convert.sh` | 依赖文件转 local_manifest（CI 副本） |
| `scripts/check-ci-parity.sh` | 只读比对本地配方常量与 CI workflow 快照 |
| `scripts/tests/test-*.sh` | preflight 回归测试 |
| `manifests/` | `orangefox-fox_14.1-pinned.xml` + `.sha256`（CI 副本） |
| `patches/` | 2 个 OrangeFox 源码补丁（CI 副本） |
| `reference/Recovery Build.yml.snapshot` | CI workflow 只读快照 |
| `docs/LOCAL_BUILD.md` | 使用与排障 |
| `docs/superpowers/{specs,plans}/` | 本规格与实施计划 |

**边界**：`build-core.sh` 不做同步、不做清理、不启容器 —— 这三件事分别归 `sync.sh`、`local-build.sh`（本地永不清理）与 CI 自己的 `Clean build worktree`（CI 侧保留）。

---

### Task 1: [已废弃 — 不改旧仓库] 准备工作区与分支

> **废弃原因**：原步骤要 `git clone ROTHKO_Twrp` 并在两个旧仓库建分支，与「不要影响旧仓库」冲突。新仓库已在 `/Users/longmo/code/pd2415-local-build` 完成 `git init`（main 分支、无 remote、未 commit）；`PD2415` 已恢复 `clean`。**不要执行本 Task 的任何命令**。以下仅保留作历史记录。

**Files:** 无（只做 git 操作）

- [ ] **Step 1: 克隆 CI 仓库到固定位置**

Run:
```bash
git clone git@github.com:long36708/ROTHKO_Twrp.git /Users/longmo/code/pd2415-local-build
cd /Users/longmo/code/pd2415-local-build
git log -1 --oneline
```
Expected: 输出最近一条提交（如 `xxxxxxx …`），`.github/workflows/Recovery Build.yml` 存在。

- [ ] **Step 2: 两个仓库各建分支**

Run:
```bash
cd /Users/longmo/code/pd2415-local-build && git switch -c feat/local-build
cd /Users/longmo/code/PD2415 && git switch -c feat/local-build
git -C /Users/longmo/code/pd2415-local-build branch --show-current
git -C /Users/longmo/code/PD2415 branch --show-current
```
Expected: 两行均为 `feat/local-build`。

- [ ] **Step 3: 确认规格文档与脚本基线**

Run:
```bash
ls -la /Users/longmo/code/PD2415/docs/superpowers/specs/
ls -la /Users/longmo/code/pd2415-local-build/.github/scripts/
sha256sum -c /Users/longmo/code/pd2415-local-build/manifests/orangefox-fox_14.1-pinned.xml.sha256
```
Expected: 规格文档存在；`check-boot-offsets.sh`、`setup-swap.sh` 存在；manifest 校验输出 `OK`。

---

### Task 2: 共享工具库与回归测试（先写测试）

**Files:**
- Create: `pd2415-local-build/scripts/tests/test-helpers.sh`
- Create: `pd2415-local-build/scripts/tests/test-preflight.sh`
- Create: `pd2415-local-build/scripts/lib/common.sh`

- [ ] **Step 1: 写测试辅助**

```bash
# scripts/tests/test-helpers.sh
#!/usr/bin/env bash
set -euo pipefail
PASS=0; FAIL=0
ok()   { printf 'ok   - %s\n' "$1"; PASS=$((PASS+1)); }
bad()  { printf 'FAIL - %s\n' "$1"; FAIL=$((FAIL+1)); }
assert_eq() { [[ "$1" == "$2" ]] && ok "$3" || bad "$3 (got '$1', want '$2')"; }
assert_status() {
  local want="$1" ; shift
  set +e; "$@" >/dev/null 2>&1; local got=$?; set -e
  [[ "$got" -eq "$want" ]] && ok "exit $want: $*" || bad "exit $got, want $want: $*"
}
summary() { printf '\n%s: %d passed, %d failed\n' "$0" "$PASS" "$FAIL"; [[ "$FAIL" -eq 0 ]]; }
```

- [ ] **Step 2: 写失败测试（覆盖 3 个前置校验）**

```bash
# scripts/tests/test-preflight.sh
#!/usr/bin/env bash
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
BUILDER="$(cd "$HERE/../.." && pwd)"
source "$HERE/test-helpers.sh"
source "$BUILDER/scripts/lib/common.sh"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT

# 1) 偏移溢出必须被拒
cat > "$TMP/overflow.mk" <<'EOF'
BOARD_KERNEL_BASE := 0x80000000
BOARD_MKBOOTIMG_ARGS := --header_version 4 --ramdisk_offset 0xa4d00000
EOF
assert_status 1 bash "$BUILDER/.github/scripts/check-boot-offsets.sh" "$TMP/overflow.mk"

# 2) 本地真实 BoardConfig 必须通过
assert_status 0 bash "$BUILDER/.github/scripts/check-boot-offsets.sh" \
  /Users/longmo/code/PD2415/BoardConfig.mk

# 3) LFS 指针文件必须被拒。assert_lfs_object 用 die -> exit 1，
#    必须在子 shell 里跑，否则会把整个测试脚本一起退出。
printf 'version https://git-lfs.github.com/spec/v1\noid sha256:deadbeef\nsize 1\n' > "$TMP/ptr"
set +e; ( assert_lfs_object "$TMP/ptr" deadbeef 50706112 ) >/dev/null 2>&1; s=$?; set -e
assert_eq "$s" "1" "LFS pointer rejected"

# 4) 真对象必须通过（用实际 sha 与尺寸）
head -c 1048576 /dev/urandom > "$TMP/real"
real_oid="$(sha256sum "$TMP/real" | cut -d' ' -f1)"
set +e; ( assert_lfs_object "$TMP/real" "$real_oid" 1048576 ) >/dev/null 2>&1; s=$?; set -e
assert_eq "$s" "0" "real LFS object accepted"

summary
```

- [ ] **Step 3: 运行测试，确认失败**

Run:
```bash
cd /Users/longmo/code/pd2415-local-build && bash scripts/tests/test-preflight.sh
```
Expected: 失败，`scripts/lib/common.sh: No such file or directory`（`common.sh` 尚不存在，`source` 在 `set -e` 下直接终止）。

- [ ] **Step 4: 实现 `scripts/lib/common.sh`**

```bash
# scripts/lib/common.sh
#!/usr/bin/env bash
# Shared helpers for OrangeFox build scripts. Sourced, never executed directly.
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
```

- [ ] **Step 5: 运行测试，确认全绿**

Run:
```bash
cd /Users/longmo/code/pd2415-local-build && bash scripts/tests/test-preflight.sh
```
Expected: `ok` 4 条，`0 failed`，退出码 0。若第 2 项失败，先确认 `/Users/longmo/code/PD2415/BoardConfig.mk` 存在且 `BOARD_KERNEL_BASE := 0x80000000` 仍在。

- [ ] **Step 6: 自查**

Run: `git -C /Users/longmo/code/pd2415-local-build diff --stat`
Expected: 只列出 3 个新文件；不做 commit。

---

### Task 3: [已废弃 — 不改 CI] 修正 CI workflow 输入

> **废弃原因**：CI 仓库保持原样，不修改 workflow。CI 的过期默认值（空仓库 URL、小写路径、`twrp_pd2415-ap2a`）由本仓库用正确参数覆盖，并在 `README.md` 与 `docs/LOCAL_BUILD.md` 中记录；`scripts/check-ci-parity.sh` 负责让差异可见。**不要执行本 Task 的任何命令**。以下仅保留作历史记录（路径已映射，但内容描述的是对 CI 仓库的改动，不适用）。

**Files:** Modify: `pd2415-local-build/.github/workflows/Recovery Build.yml:30-55`

- [ ] **Step 1: 改 4 个 default 值**

把 `workflow_dispatch.inputs` 中以下默认值逐行替换：

```yaml
      DEVICE_TREE_URL:
        description: 'DEVICE_TREE_URL'
        required: true
        default: 'https://github.com/long36708/PD2415'
      DEVICE_PATH:
        description: 'DEVICE_PATH'
        required: true
        default: 'device/VIVO/PD2415'
      DEVICE_NAME:
        description: 'DEVICE_NAME'
        required: true
        default: 'PD2415'
      MAKEFILE_NAME:
        description: 'MAKEFILE_NAME (不带 -eng 后缀)'
        required: true
        default: 'twrp_PD2415'
```

（`DEVICE_TREE_URL` 原默认 `device_vivo_pd2415_twrp` 已确认是 0 提交的空仓库；`BUILD_TARGET` 保持 `vendorbootimage`，`JAVA_VERSION` 保持 `17`。）

- [ ] **Step 2: 校验 workflow YAML 仍可解析**

Run:
```bash
python3 -I -c "
import sys
try:
    import yaml
except ImportError:
    print('PyYAML unavailable, falling back to grep'); sys.exit(0)
d=yaml.safe_load(open('/Users/longmo/code/pd2415-local-build/.github/workflows/Recovery Build.yml'))
# PyYAML (YAML 1.1) parses the bare key `on:` as boolean True.
top = d.get('on', d.get(True, {}))
i = top['workflow_dispatch']['inputs']
for k in ('DEVICE_TREE_URL','DEVICE_PATH','DEVICE_NAME','MAKEFILE_NAME','BUILD_TARGET'):
    print(k, '=', i[k]['default'])
"
```
Expected: 五行分别为 `https://github.com/long36708/PD2415`、`device/VIVO/PD2415`、`PD2415`、`twrp_PD2415`、`vendorbootimage`。（若无 PyYAML，用 `grep -n "default:"` 人工核对。）

- [ ] **Step 3: 确认没有引入大小写不一致**

Run:
```bash
grep -nE 'device/vivo/pd2415|twrp_pd2415-ap2a|DEVICE_NAME.*pd2415|device_vivo_pd2415_twrp' \
  "/Users/longmo/code/pd2415-local-build/.github/workflows/Recovery Build.yml"
```
Expected: 无输出（这些旧值应全部消失）。

---

### Task 4: 抽出 `scripts/build-core.sh`（核心，本地自包含配方）

**Files:** Create: `pd2415-local-build/scripts/build-core.sh`

> 这一步把 workflow 的 `Apply OrangeFox setup patches`(423-490)、`Install device tree`(492-510)、`Sync Device Dependencies`(563-576)、`Validate boot image offsets`(540-561)、`Building OrangeFox`(602-674)、`Verify recovery payload`(688-802)、`Package vendor_boot image`(814-1000)、`Collect release artifact`(1010-1089) 八段合并为单一脚本。**清理步骤 `Clean build worktree` 不进此脚本**，由 CI 自己保留。

- [ ] **Step 1: 写脚本**

```bash
#!/usr/bin/env bash
# scripts/build-core.sh — the ONE OrangeFox build recipe.
# Called by .github/workflows/Recovery Build.yml and by scripts/local-build.sh.
# Deliberately does NOT sync sources or clean the worktree: callers own those.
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
SYNC_METHOD="${SYNC_METHOD:-pinned}"

mkdir -p "$ARTIFACTS_DIR" "$CCACHE_DIR"

# ---- 1. OrangeFox setup patches (pinned path only) ----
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
if [[ "$SYNC_METHOD" == "pinned" ]]; then
  apply_patch "$TOP/build/make"  "$BUILDER/patches/orangefox-build-make.patch"
  apply_patch "$TOP/vendor/twrp" "$BUILDER/patches/orangefox-vendor-twrp.patch"
  for marker in BUILD_BROKEN_PLUGIN_VALIDATION Fox_Before_Recovery_Image; do
    grep -qr "$marker" "$TOP/build/make" || die "build/make missing OrangeFox marker: $marker"
  done
  grep -q "orangefox_soong.mk" "$TOP/vendor/twrp/config/BoardConfigSoong.mk" ||
    die "vendor/twrp did not pick up orangefox_soong.mk"
  log "OrangeFox markers verified"
fi

# ---- 2. install device tree ----
[[ -d "$DEVICE_TREE_DIR" ]] || die "device tree dir missing: $DEVICE_TREE_DIR"
mkdir -p "$DT"
rsync -a --delete --exclude .git --exclude docs "$DEVICE_TREE_DIR/" "$DT/"
find "$DT" -type f -name '*.sh' -exec chmod +x {} +
log "device tree installed at $DT"

# ---- 3. LFS preflight (CI already runs git lfs pull; harmless there too) ----
assert_lfs_object "$PLATFORM_LZ4" "$LFS_OID" "$LFS_SIZE"

# ---- 4. boot offset validation, MUST run before compiling ----
bash "$BUILDER/.github/scripts/check-boot-offsets.sh" "$DT/BoardConfig.mk"

# ---- 5. device dependencies (no-op on this tree) ----
for dep in omni twrp; do
  if [[ -f "$DT/$dep.dependencies" ]]; then
    (cd "$TOP" && bash "$BUILDER/scripts/convert.sh" "$DT/$dep.dependencies")
    break
  fi
done

# ---- 6. build ----
export ALLOW_MISSING_DEPENDENCIES=true
export FOX_BUILD_DEVICE="$DEVICE_NAME" FOX_AB_DEVICE=1 FOX_VIRTUAL_AB_DEVICE=1
export OF_FORCE_PREBUILT_KERNEL=1 OF_LOW_MEMORY_BUILD=1
export GOMEMLIMIT=3GiB GOGC=20 _JAVA_OPTIONS=-Xmx3g
export USE_CCACHE=1 CCACHE_EXEC=/usr/bin/ccache CCACHE_DIR="$CCACHE_DIR"
export CCACHE_COMPILERCHECK=content CCACHE_COMPRESS=true
ccache -M "${CCACHE_MAXSIZE:-8G}" >/dev/null
ccache -z >/dev/null

BUILD_LOG="$ARTIFACTS_DIR/orangefox-build.log"
: > "$BUILD_LOG"
cd "$TOP"
set +u; source build/envsetup.sh; set -u
lunch "${MAKEFILE_NAME}-eng"
printconfig || true
fox_env="/tmp/${DEVICE_NAME}/fox_env.sh"
if [[ ! -f "$fox_env" ]]; then
  mkdir -p "$(dirname "$fox_env")"; export > "$fox_env"
  log "printconfig did not emit $fox_env; used current env as fallback"
fi
for target in $BUILD_TARGET; do
  log "BUILD TARGET: $target"
  if ! make "$target" -j"$BUILD_JOBS" 2>&1 | tee -a "$BUILD_LOG"; then
    grep -n -A 12 '^FAILED' "$BUILD_LOG" | head -150 || true
    die "build target failed: $target"
  fi
  log "TARGET OK: $target"
done

# ---- 7. recovery payload verification (no prebuilt/recovery_modules on this tree) ----
ROOT="$PRODUCT/recovery/root"
[[ -d "$ROOT" ]] || die "no recovery root at $ROOT"
for f in "$ROOT/ramdisk-files.txt" "$ROOT/ramdisk-files.sha256sum"; do
  [[ -f "$f" ]] || log "WARNING: missing $(basename "$f")"
done
if [[ -f "$BUILD_LOG" ]] && grep -q 'mkbootfs: cannot open directory' "$BUILD_LOG"; then
  log "WARNING: mkbootfs could not open vendor_ramdisk dir"
fi

# ---- 8. package vendor_boot, route B ----
FINAL="$ARTIFACTS_DIR/${DEVICE_NAME}-vendor-boot.img"
UNPACK="$TOP/system/tools/mkbootimg/unpack_bootimg.py"
MKBOOTIMG="$TOP/system/tools/mkbootimg/mkbootimg.py"
AVBTOOL="$TOP/external/avb/avbtool.py"
for f in "$PRODUCT/vendor_boot.img" "$UNPACK" "$MKBOOTIMG" "$AVBTOOL" "$PLATFORM_LZ4"; do
  [[ -f "$f" ]] || die "missing route B input: $f"
done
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
python3 "$AVBTOOL" add_hash_footer \
  --image "$WORK/vendor_boot.img" --partition_size "$PART_SIZE" \
  --partition_name vendor_boot --hash_algorithm sha256 \
  --salt "$AVB_SALT" --algorithm NONE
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
sha256sum "$FINAL" > "$FINAL.sha256"

# ---- 9. collect artifacts + build info ----
for img in "$PRODUCT"/OrangeFox-*.img "$PRODUCT"/OrangeFox-*.zip; do
  [[ -e "$img" ]] || continue
  case "$img" in
    *.zip) unzip -Z1 "$img" 2>/dev/null | grep -qE '\.img$' || continue ;;
  esac
  cp -fp "$img" "$ARTIFACTS_DIR/"
done
[[ -f "$PRODUCT/recovery.img" ]] && cp -fp "$PRODUCT/recovery.img" "$ARTIFACTS_DIR/"
cat > "$ARTIFACTS_DIR/build-info.md" <<EOF
OrangeFox local/CI build for ${DEVICE_NAME}.

- manifest: orangefox-fox_14.1-pinned.xml (662 projects)
- device tree commit: $(git -C "$DEVICE_TREE_DIR" rev-parse HEAD 2>/dev/null || echo n/a)
- DEVICE_PATH:      ${DEVICE_PATH}
- MAKEFILE_NAME:    ${MAKEFILE_NAME}-eng
- BUILD_TARGET:     ${BUILD_TARGET}
- BUILD_JOBS:       ${BUILD_JOBS}
- SYNC_METHOD:      ${SYNC_METHOD}
- GOMEMLIMIT/GOGC:  ${GOMEMLIMIT} / ${GOGC}
EOF
(cd "$ARTIFACTS_DIR" && sha256sum * > sha256sums.txt)
log "DONE: $FINAL"
```

- [ ] **Step 2: 语法检查**

Run: `bash -n /Users/longmo/code/pd2415-local-build/scripts/build-core.sh`
Expected: 无输出，退出码 0。

- [ ] **Step 3: 静态核对与 workflow 的一致性**

Run:
```bash
grep -nE 'GOMEMLIMIT|GOGC|OF_LOW_MEMORY_BUILD|vendorbootimage|printconfig|134217728|aee087a5' \
  /Users/longmo/code/pd2415-local-build/scripts/build-core.sh
```
Expected: 与 workflow 602-625、814-923 行的同名值一致。

---

### Task 5: [已废弃 — 不改 CI] CI workflow 改为薄封装

> **废弃原因**：CI 仓库保持原样，不做薄封装改造。本地配方自包含在 `scripts/build-core.sh`，与 CI 的关系改为「只读快照 + `check-ci-parity.sh` 漂移提示」。**不要执行本 Task 的任何命令**。以下仅保留作历史记录。

**Files:** Modify: `pd2415-local-build/.github/workflows/Recovery Build.yml`（删除行 423-1000 与 1010-1089 两段；保留 116-421 环境准备、1002-1008 `Report compiler cache`、1091-1166 ccache/artifact/diagnose、1168-1178 清理、1180+ release job）

- [ ] **Step 1: 用单个步骤替换八段内联逻辑**

删除 `Apply OrangeFox setup patches`(423) → `Package vendor_boot image`(1000) 与 `Collect release artifact`(1010-1089) 两段，在原位置插入下面这一个步骤（`Report compiler cache` 保留不动）：

```yaml
      - name: Build OrangeFox (shared recipe)
        shell: bash
        env:
          FOX_TOP: ${{ env.ORANGEFOX_TOP }}
          BUILDER_DIR: ${{ github.workspace }}/builder
          DEVICE_TREE_DIR: ${{ github.workspace }}/device-tree
          DEVICE_PATH: ${{ github.event.inputs.DEVICE_PATH }}
          MAKEFILE_NAME: ${{ github.event.inputs.MAKEFILE_NAME }}
          DEVICE_NAME: ${{ github.event.inputs.DEVICE_NAME }}
          BUILD_TARGET: ${{ github.event.inputs.BUILD_TARGET }}
          ARTIFACTS_DIR: ${{ github.workspace }}/artifacts
          CCACHE_DIR: ${{ env.CCACHE_DIR }}
          SYNC_METHOD: ${{ github.event.inputs.SYNC_METHOD }}
          BUILD_JOBS: '4'
        run: bash "$BUILDER_DIR/scripts/build-core.sh"
```

- [ ] **Step 2: 保留并核对以下步骤仍在**

Run:
```bash
grep -nE '^      - name:' "/Users/longmo/code/pd2415-local-build/.github/workflows/Recovery Build.yml"
```
Expected: 仍可见 `Sync OrangeFox sources`、`Setup build swap`、`Check runner capacity`、`Restore compiler cache`、`Build OrangeFox (shared recipe)`、`Report compiler cache`、`Save compiler cache`、`Upload release artifact`、`Upload build diagnostics`、`Diagnose build failure`、`Clean build worktree`。

- [ ] **Step 3: 核对 `Clean build worktree` 未被改动，且只存在于 CI**

Run:
```bash
grep -n 'rm -rf "\$ORANGEFOX_TOP"' "/Users/longmo/code/pd2415-local-build/.github/workflows/Recovery Build.yml"
grep -rn 'ORANGEFOX_TOP' /Users/longmo/code/pd2415-local-build/scripts/build-core.sh
```
Expected: 第一条有输出；第二条无输出（build-core.sh 不做清理，用 `FOX_TOP`）。

- [ ] **Step 4: 把日志路径改到 `artifacts/`**

`build-core.sh` 把构建日志写到 `$ARTIFACTS_DIR/orangefox-build.log`（即 `$GITHUB_WORKSPACE/artifacts/orangefox-build.log`），而旧的诊断步骤仍指向工作区根目录。改两处：

```yaml
      - name: Upload build diagnostics
        if: always()
        uses: actions/upload-artifact@v4
        with:
          name: orangefox-${{ github.event.inputs.DEVICE_NAME }}-logs-${{ github.run_id }}-${{ github.run_attempt }}
          path: artifacts/orangefox-build.log
          if-no-files-found: warn
          retention-days: 14
```

并把 `Diagnose build failure` 步骤开头改为：

```yaml
          log="$GITHUB_WORKSPACE/artifacts/orangefox-build.log"
          product="$ORANGEFOX_TOP/out/target/product/${{ github.event.inputs.DEVICE_NAME }}"
```

Run:
```bash
grep -n 'orangefox-build.log' "/Users/longmo/code/pd2415-local-build/.github/workflows/Recovery Build.yml"
```
Expected: 只剩 `artifacts/orangefox-build.log` 两处，不再出现根目录裸路径。

- [ ] **Step 5: YAML 解析校验**

Run:
```bash
python3 -I -c "
try:
    import yaml
except ImportError:
    raise SystemExit('install PyYAML or use: ruby -ryaml -e \"YAML.load_file(ARGV[0])\" path')
d=yaml.safe_load(open('/Users/longmo/code/pd2415-local-build/.github/workflows/Recovery Build.yml'))
print('jobs:', list(d['jobs']))
print('steps:', len(d['jobs']['build']['steps']))
"
```
Expected: `jobs: ['build', 'release']`，steps 数量约 20，无解析异常。

---

### Task 6: 一次性同步脚本 `scripts/sync.sh`

**Files:** Create: `pd2415-local-build/scripts/sync.sh`

- [ ] **Step 1: 写同步脚本（在容器内执行）**

```bash
#!/usr/bin/env bash
# scripts/sync.sh — one-time OrangeFox 14.1 source sync. Run INSIDE the container.
# Re-run only when intentionally upgrading the OrangeFox baseline.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
source "$HERE/lib/common.sh"
require_env FOX_TOP BUILDER_DIR

BRANCH="${MANIFEST_BRANCH:-14.1}"
PINNED="$BUILDER_DIR/manifests/orangefox-fox_${BRANCH}-pinned.xml"
AOSP_MIRROR="${AOSP_MIRROR:-https://mirrors.ustc.edu.cn/aosp}"
[[ -f "$PINNED" ]] || die "missing pinned manifest: $PINNED"
(cd "$(dirname "$PINNED")" && sha256sum --check --strict "$(basename "$PINNED").sha256")

mkdir -p "$FOX_TOP"
cd "$FOX_TOP"
if [[ ! -d .repo ]]; then
  MANIFEST_REPO="$(mktemp -d)"
  cp "$PINNED" "$MANIFEST_REPO/default.xml"
  git -C "$MANIFEST_REPO" init --initial-branch=main --quiet
  git -C "$MANIFEST_REPO" config user.name "OrangeFox Local"
  git -C "$MANIFEST_REPO" config user.email "orangefox-local@localhost"
  git -C "$MANIFEST_REPO" add default.xml
  git -C "$MANIFEST_REPO" commit --quiet -m "Pinned OrangeFox ${BRANCH} manifest"
  git config --global protocol.file.allow always
  git config --global http.lowSpeedLimit 1
  git config --global http.lowSpeedTime 600
  git config --global http.version HTTP/1.1
  git config --global http.postBuffer 524288000
  # GitHub HTTPS is slow/unstable here; SSH is authenticated and reliable.
  git config --global url."git@github.com:".insteadOf "https://github.com/"
  repo init --depth=1 -u "file://${MANIFEST_REPO}" -b main -m default.xml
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
  rm -rf "$MANIFEST_REPO"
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
log "sync complete: $(grep -c '<project ' "$BUILDER_DIR/manifests/orangefox-fox_${BRANCH}-pinned.xml") pinned projects"
```

- [ ] **Step 2: 语法检查**

Run: `bash -n /Users/longmo/code/pd2415-local-build/scripts/sync.sh`
Expected: 退出码 0。

- [ ] **Step 3: 确认没有把清理逻辑混进来**

Run:
```bash
grep -nE 'rm -rf "\$FOX_TOP"|rm -rf .repo$|Clean build' \
  /Users/longmo/code/pd2415-local-build/scripts/sync.sh
```
Expected: 无输出。

---

### Task 7: 容器镜像 `docker/Dockerfile`

**Files:** Create: `pd2415-local-build/docker/Dockerfile`

- [ ] **Step 1: 写 Dockerfile**

```dockerfile
# syntax=docker/dockerfile:1
# OrangeFox 14.1 (AOSP 14) build env. The source tree lives in a Docker named
# volume (native ext4), NEVER bind-mounted from the case-insensitive macOS host.
FROM ubuntu:24.04

ENV DEBIAN_FRONTEND=noninteractive LANG=C.UTF-8 LC_ALL=C.UTF-8 TZ=Etc/UTC

RUN apt-get update && apt-get install -y --no-install-recommends \
      bc bison build-essential ccache cpio curl device-tree-compiler flex g++-multilib \
      gcc-multilib git git-lfs gnupg gperf imagemagick \
      lib32ncurses-dev lib32readline-dev lib32z1-dev libelf-dev \
      liblz4-tool libncurses-dev libsdl1.2-dev libssl-dev libxml2 \
      libxml2-utils lz4 openjdk-17-jdk-headless \
      pngcrush python-is-python3 python3 ripgrep rsync schedtool squashfs-tools \
      unzip xsltproc zip zlib1g-dev \
    && apt-get clean && rm -rf /var/lib/apt/lists/*

RUN curl -fsSL --retry 5 --retry-all-errors \
      https://storage.googleapis.com/git-repo-downloads/repo -o /usr/local/bin/repo \
    && chmod a+x /usr/local/bin/repo

RUN git lfs install --system \
    && git config --system http.version HTTP/1.1 \
    && git config --system http.postBuffer 524288000 \
    && git config --system core.compression 0 \
    && git config --system safe.directory '*'

# Non-root build user; GID 20 = macOS 'staff', so named-volume ownership matches.
ARG BUILD_USER=build
ARG BUILD_UID=1000
ARG BUILD_GID=20
RUN useradd -m -N -u "${BUILD_UID}" -g "${BUILD_GID}" -s /bin/bash "${BUILD_USER}" \
    && usermod -aG sudo "${BUILD_USER}" \
    && echo "${BUILD_USER} ALL=(ALL) NOPASSWD:ALL" > "/etc/sudoers.d/${BUILD_USER}" \
    && chmod 0440 "/etc/sudoers.d/${BUILD_USER}"

ENV CCACHE_DIR=/ccache USE_CCACHE=1
WORKDIR /fox
USER build
CMD ["/bin/bash"]
```

- [ ] **Step 2: 构建镜像**

Run:
```bash
open -a Docker   # 若 daemon 未运行，等它起来
docker info --format '{{.ServerVersion}}'   # 确认 daemon 就绪
cd /Users/longmo/code/pd2415-local-build && docker build \
  --build-arg BUILD_UID="$(id -u)" --build-arg BUILD_GID="$(id -g)" \
  -t ofox-build:14.1 -f docker/Dockerfile docker/
```
Expected: 构建成功，`docker images ofox-build` 显示 `14.1` 标签。

- [ ] **Step 3: 核对容器内工具链**

Run:
```bash
docker run --rm ofox-build:14.1 bash -c '
  java -version 2>&1 | head -1; repo --version 2>&1 | head -1;
  git lfs version; ccache --version | head -1; python3 --version'
```
Expected: `openjdk version "17.x"`, repo 版本行, `git-lfs/3.x`, `ccache version 4.x`, `Python 3.12.x`。

---

### Task 8: 宿主侧 `scripts/local-build.sh`

**Files:** Create: `pd2415-local-build/scripts/local-build.sh`

- [ ] **Step 1: 写脚本**

```bash
#!/usr/bin/env bash
# scripts/local-build.sh — host-side orchestrator for local incremental builds.
# Usage: local-build.sh [--clean|--sync|--shell]
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
BUILDER="$(cd "$HERE/.." && pwd)"
source "$HERE/lib/common.sh"

DEVICE_TREE="${DEVICE_TREE:-/Users/longmo/code/PD2415}"
ARTIFACTS="${ARTIFACTS:-/Users/longmo/twrp/artifacts}"
IMAGE="${IMAGE:-ofox-build:14.1}"
VM_MEMORY="${VM_MEMORY:-16g}"
BUILD_JOBS="${BUILD_JOBS:-4}"
MODE="${1:-build}"

[[ -d "$DEVICE_TREE/.git" ]] || die "device tree not found: $DEVICE_TREE"
docker info >/dev/null 2>&1 || die "Docker daemon not running; run: open -a Docker"
mkdir -p "$ARTIFACTS"

# LFS must be materialized on the HOST before rsync into the container.
LFS_FILE="$DEVICE_TREE/prebuilt/vendor_ramdisk/platform.cpio.lz4"
LFS_OID=b8d6bf107e1618ee0c82df83b0f44a0b5a282cc07b21ce89183982641e7d3749
if [[ "$(stat -f%z "$LFS_FILE" 2>/dev/null || echo 0)" -lt 1048576 ]]; then
  log "LFS pointer detected; pulling real object"
  command -v git-lfs >/dev/null || die "git-lfs missing; run: brew install git-lfs && git lfs install"
  git -C "$DEVICE_TREE" lfs pull
fi
assert_lfs_object "$LFS_FILE" "$LFS_OID" 50706112

COMMON_RUN=(
  --rm
  --memory "$VM_MEMORY"
  --cpus 8
  --ulimit nofile=1048576:1048576
  --shm-size=2g
  -v ofox-src:/fox
  -v ofox-out:/fox/out
  -v ofox-ccache:/ccache
  -v "$BUILDER:/builder:ro"
  -v "$DEVICE_TREE:/device-tree:ro"
  -v "$ARTIFACTS:/artifacts"
  -e FOX_TOP=/fox
  -e BUILDER_DIR=/builder
  -e DEVICE_TREE_DIR=/device-tree
  -e DEVICE_PATH=device/VIVO/PD2415
  -e MAKEFILE_NAME=twrp_PD2415
  -e DEVICE_NAME=PD2415
  -e BUILD_TARGET=vendorbootimage
  -e ARTIFACTS_DIR=/artifacts
  -e CCACHE_DIR=/ccache
  -e SYNC_METHOD=pinned
  -e MANIFEST_BRANCH=14.1
  -e BUILD_JOBS="$BUILD_JOBS"
)

case "$MODE" in
  --sync)
    docker volume create ofox-src >/dev/null
    docker volume create ofox-out >/dev/null
    docker volume create ofox-ccache >/dev/null
    docker run "${COMMON_RUN[@]}" -w /fox "$IMAGE" bash /builder/scripts/sync.sh
    ;;
  --clean)
    docker volume rm ofox-out >/dev/null 2>&1 || true
    docker volume create ofox-out >/dev/null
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
  *) die "usage: $0 [--clean|--sync|--shell]" ;;
esac
```

- [ ] **Step 2: 语法检查与 `--help` 行为**

Run:
```bash
chmod +x /Users/longmo/code/pd2415-local-build/scripts/local-build.sh
bash -n /Users/longmo/code/pd2415-local-build/scripts/local-build.sh
/Users/longmo/code/pd2415-local-build/scripts/local-build.sh --bogus 2>&1 | tail -1
```
Expected: 语法检查 0；末行 `ERROR: usage: ... [--clean|--sync|--shell]`。

- [ ] **Step 3: 核对没有任何宿主大树 bind mount**

Run:
```bash
grep -nE 'aosp-16|aosp-out.img|/Users/longmo/twrp/aosp' \
  /Users/longmo/code/pd2415-local-build/scripts/local-build.sh
```
Expected: 无输出（`ARTIFACTS` 落在 `/Users/longmo/twrp/artifacts` 是允许的，那是产物目录，不是源码树）。

---

### Task 9: 文档 `docs/LOCAL_BUILD.md`

**Files:** Create: `pd2415-local-build/docs/LOCAL_BUILD.md`

- [ ] **Step 1: 写使用文档**

````markdown
# 本地构建 PD2415 OrangeFox

## 一次性准备

1. Docker Desktop → Settings → Resources：**Disk image size ≥ 200 GiB**、**Memory 18 GiB**、**CPUs 8**。构建时关闭其他大内存应用。
2. `brew install git-lfs && git lfs install && git -C /Users/longmo/code/PD2415 lfs pull`
   验证：`stat -f%z .../platform.cpio.lz4` 应为 `50706112`。
3. `cd /Users/longmo/code/pd2415-local-build && docker build --build-arg BUILD_UID=$(id -u) --build-arg BUILD_GID=$(id -g) -t ofox-build:14.1 -f docker/Dockerfile docker/`
4. `./scripts/local-build.sh --sync` —— **只需一次**，约 2–4 h，同步 662 个 pinned 项目到 `ofox-src` 卷。

## 日常

```bash
./scripts/local-build.sh            # 增量构建，5–20 min
./scripts/local-build.sh --clean    # 只清 out/，源码与 ccache 保留
./scripts/local-build.sh --shell    # 进容器排查
./scripts/local-build.sh --sync     # 仅升级 OrangeFox 基线时
```

产物在 `/Users/longmo/twrp/artifacts/`：`PD2415-vendor-boot.img`（严格 128 MiB）、`.sha256`、`build-info.md`、`orangefox-build.log`。

## 不要做

- 不要把 `ofox-src` 换成 macOS 宿主目录的 bind mount（大小写不敏感 + FD 上限，会重演 build1/2）
- 不要复用 `/Users/longmo/twrp/aosp-16`（AOSP 16 TWRP minimal，基线不同）
- 不要照搬旧 `build3.sh` 的 `SOONG_GOMEMLIMIT=18GiB` / `-j8`（那是完整 AOSP 16 的参数）
- 不要在本地跑 `Clean build worktree` 等价操作

## CI

GitHub Actions 保留用于发版与回归，调用同一份 `scripts/build-core.sh`。CI 的 `Clean build worktree` 只作用于 ephemeral runner，不影响本地卷。
````

- [ ] **Step 2: 核对文档路径与脚本一致**

Run:
```bash
grep -nE 'ofox-src|ofox-out|ofox-ccache|PD2415-vendor-boot|local-build.sh' \
  /Users/longmo/code/pd2415-local-build/docs/LOCAL_BUILD.md
```
Expected: 与 `scripts/local-build.sh` 里的卷名和产物名完全一致。

---

### Task 10: 端到端验收（Phase 1–3）

**Files:** 无新增

- [ ] **Step 1: 回归测试再跑一次**

Run: `cd /Users/longmo/code/pd2415-local-build && bash scripts/tests/test-preflight.sh`
Expected: `0 failed`。

- [ ] **Step 2: 一次性同步**

Run: `cd /Users/longmo/code/pd2415-local-build && ./scripts/local-build.sh --sync 2>&1 | tee /tmp/ofox-sync.log`
Expected: 日志出现 `sync complete: 662 pinned projects`；`docker volume inspect ofox-src` 成功；`du -sh` 在容器内 `/fox` 约 85 GiB。

- [ ] **Step 3: 校验补丁 marker（同步后、编译前）**

Run:
```bash
docker run --rm -v ofox-src:/fox -v /Users/longmo/code/pd2415-local-build:/builder:ro ofox-build:14.1 bash -c '
  grep -qr BUILD_BROKEN_PLUGIN_VALIDATION /fox/build/make && echo "marker1 OK";
  grep -qr Fox_Before_Recovery_Image /fox/build/make && echo "marker2 OK";
  grep -q orangefox_soong.mk /fox/vendor/twrp/config/BoardConfigSoong.mk && echo "vendor/twrp OK"'
```
Expected: 三行 `OK`（补丁在首次 `build-core.sh` 运行时幂等应用；此步若尚未应用属预期，Step 4 会应用）。

- [ ] **Step 4: 首次完整构建**

Run: `cd /Users/longmo/code/pd2415-local-build && ./scripts/local-build.sh 2>&1 | tee /tmp/ofox-build1.log`
Expected: `DONE: /artifacts/PD2415-vendor-boot.img`；`stat -f%z /Users/longmo/twrp/artifacts/PD2415-vendor-boot.img` = `134217728`；`build-info.md` 存在且记录设备树 commit。

- [ ] **Step 5: 结构自检**

Run:
```bash
cd /Users/longmo/twrp/artifacts && sha256sum -c PD2415-vendor-boot.img.sha256 && \
  grep -E 'DEVICE_PATH|MAKEFILE_NAME|BUILD_TARGET|BUILD_JOBS' build-info.md
```
Expected: `OK`；四行参数分别为 `device/VIVO/PD2415`、`twrp_PD2415-eng`、`vendorbootimage`、`4`。

- [ ] **Step 6: 用容器内的工具解包自检，并与 CI 产物对比**

Run:
```bash
stat -f%z /Users/longmo/twrp/artifacts/PD2415-vendor-boot.img
docker run --rm \
  -v ofox-src:/fox:ro \
  -v /Users/longmo/twrp/artifacts:/artifacts:ro \
  ofox-build:14.1 \
  python3 /fox/system/tools/mkbootimg/unpack_bootimg.py \
    --boot_img /artifacts/PD2415-vendor-boot.img --out /tmp/vb-local-check | head -20
```
Expected: `134217728`；输出含 `vendor boot image header version: 4`、`dtb size:` 非 0，并列出两个 `vendor_ramdisk*`。若已有 CI Release 产物，再比尺寸、header、片段数（内容不必逐字节相同，构建时间戳不同）。

- [ ] **Step 7: 增量验证（关键验收）**

不改任何文件，再跑一次并计时（macOS 无 `/usr/bin/time -p`，用 `date`）：
```bash
cd /Users/longmo/code/pd2415-local-build
start=$(date +%s)
./scripts/local-build.sh 2>&1 | tee /tmp/ofox-build2.log
end=$(date +%s)
echo "elapsed=$((end-start))s"
```
Expected: `elapsed` < 1200（20 min）；日志里 `TARGET OK: vendorbootimage`；`ccache -s` 命中率 > 0；`PD2415-vendor-boot.img` 仍为 `134217728` 字节。

- [ ] **Step 8: 最终自查与改动清单**

Run:
```bash
git -C /Users/longmo/code/pd2415-local-build status --short
git -C /Users/longmo/code/pd2415-local-build diff --stat
git -C /Users/longmo/code/PD2415 status --short
```
Expected: 列出所有新增/修改文件，供用户审阅；**无 commit、无 push**。

---

## Self-Review（对照规格）

| 规格章节 | 覆盖任务 |
|---|---|
| §3 D1 大树在命名卷、不 bind mount | Task 7、Task 8 Step 3 |
| §3 D2 方案 A | Task 7、Task 8 |
| §3 D3 构建配方（**修订后**：本地自包含，不共用 CI） | Task 4 + `scripts/check-ci-parity.sh` |
| §3 D4 一次性同步后不重拉 | Task 6、Task 8 `--sync`、Task 10 Step 2 |
| §3 D5 不复用 aosp-16 | Task 8 Step 3、Task 9「不要做」 |
| §3 D6 参数对齐（大写路径/空仓库 URL） | Task 3、Task 4、Task 8 |
| §3 D7 低内存参数 | Task 4 `export` 段、Task 7 JDK17/24.04 |
| §3 D8 LFS 预检 | Task 2（测试）、Task 4 Step 3、Task 8 |
| §3 D9 清理归调用方 | Task 5 Step 3、Task 6 Step 3 |
| §5 组件接口 | Task 2/4/6/7/8 |
| §8 镜像改写与重试 | Task 6 |
| §10 编译前/中/后校验 | Task 4（偏移、LFS、marker、结构）、Task 10 |
| §11 CI 一致性 | Task 5、`build-info.md` |
| §12 风险回退 | Task 9 文档、Task 10 增量验收 |
| §13 Phase 1–3 | Task 6–9（Phase 1 脚手架，已在新仓库落地）、Task 10（Phase 2–3 验收） |

**已废弃的 Phase 0 / Phase 4**：两者都要求修改 CI 仓库，与「不要影响旧仓库」冲突，已取消。CI 保持原样继续做发版/回归；本仓库不负责 CI 触发策略。

**脚手架落地状态**：Task 2、4、6、7、8、9 的代码已写入新仓库（路径见 File Structure），`PD2415` 与 `ROTHKO_Twrp` 均未改动。剩下的是 Task 10 的端到端验收（需要 Docker daemon、一次性同步与完整构建），以及用户对是否 commit 新仓库的决定。

---

## Execution Handoff（按新约束修订）

脚手架已落地，不需要再逐 Task 派 subagent。下一步只有两件事：

1. **端到端验收**（Task 10）：启动 Docker Desktop → 调整 Resources → `docker build` → `--sync` → 首构建 → 增量构建计时。这一步耗时长，可在你方便时执行。
2. **是否 commit 新仓库**：目前只有 `git init`，所有文件为未跟踪状态。提交与否由你决定，我不会自动 commit / push。

需要我开始跑验收，或者先把某个脚本按你的习惯调整吗？
