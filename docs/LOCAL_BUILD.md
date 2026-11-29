# 本地构建 PD2415 OrangeFox

本仓库自包含（不含设备树），**不修改** `PD2415` 设备树仓库，也**不修改** `ROTHKO_Twrp` CI 仓库。前置条件见根目录 README：把 `PD2415` 克隆到同级目录，并确认 `ssh -T git@github.com` 可认证。

## 一次性准备

1. Docker Desktop → Settings → Resources：**Disk image size ≥ 200 GiB**、**Memory 18 GiB**、**CPUs 8**。构建时关闭其他大内存应用。
2. LFS 对象**无需手动处理**。`scripts/prepare-device-tree.sh` 会在每次构建前自动：
   - 把 `PD2415` 只读 rsync 到工作副本 `$WORK_ROOT/device-tree-work`（排除 `.git`、`docs`）
   - 通过 Git LFS batch API 下载真实对象到工作副本（50,706,112 字节），校验 sha256
   - 记录源 commit 到工作副本的 `.device-tree-commit`

   所以**不用装 git-lfs，也不用在旧仓库跑 `git lfs pull`**。想单独验证：

   ```bash
   ./scripts/prepare-device-tree.sh
   stat -f%z $WORK_ROOT/device-tree-work/prebuilt/vendor_ramdisk/platform.cpio.lz4
   # 应为 50706112
   ```

3. 构建镜像：

   ```bash
   cd <本仓库>
   docker build --build-arg BUILD_UID=$(id -u) --build-arg BUILD_GID=$(id -g) \
     -t ofox-build:14.1 .
   ```

4. 一次性同步源码（662 个 pinned 项目，约 2–4 h，仅此一次）：

   ```bash
   ./scripts/local-build.sh --sync
   ```

   源码落到命名卷 `ofox-src`（VM 内原生 ext4）。之后**不再重同步**，除非主动升级 OrangeFox 基线。

## 日常

```bash
./scripts/local-build.sh            # rsync 设备树 → 增量构建 → 产物（5–20 min）
./scripts/local-build.sh --clean    # 只清 out/ 卷，源码与 ccache 保留
./scripts/local-build.sh --shell    # 进容器排查
./scripts/local-build.sh --parity   # 比对本地配方与 CI workflow 快照
./scripts/local-build.sh --sync     # 仅升级 OrangeFox 基线时
./scripts/tests/test-preflight.sh   # 前置校验的回归测试（无需 Docker）
```

产物在 `$ARTIFACTS`（默认 `$TMPDIR/pd2415-orangefox/artifacts/`）：

| 文件 | 说明 |
|---|---|
| `PD2415-vendor-boot.img` | **最终可刷镜像**，严格 134217728 字节 |
| `PD2415-vendor-boot.img.sha256` | 校验和 |
| `build-info.md` | 设备树 commit、全部构建参数 |
| `orangefox-build.log` | 完整构建日志 |

## 与 CI 的关系

CI 仓库保持原样，继续用于发版与回归。本仓库不复用地改它的 workflow，而是：

- `reference/Recovery Build.yml.snapshot` 保存一份 CI workflow 只读快照
- `scripts/check-ci-parity.sh` 比对关键常量（`--base`、`--ramdisk_offset`、分区大小、AVB salt、`GOMEMLIMIT`、`GOGC`、ccache 上限），让配方漂移可见
- 已知预期差异：CI 的 `DEVICE_TREE_URL` 指向一个 0 提交的空仓库、`DEVICE_PATH` 用小写 `device/vivo/pd2415`、`MAKEFILE_NAME` 是 `twrp_pd2415-ap2a`。本仓库用正确值 `device/VIVO/PD2415`、`twrp_PD2415-ap2a-eng`、`PD2415`

若本地修了某个 CI 也需要的 bug，需要**单独、经确认**地改动 `ROTHKO_Twrp`；本仓库不会写入它。

## 三个命名卷

| 卷 | 挂载点 | 内容 |
|---|---|---|
| `ofox-src` | `/fox` | OrangeFox 14.1 源码树 ~85 GiB |
| `ofox-out` | `/fox/out` | 增量 `out/` ~40 GiB |
| `ofox-ccache` | `/ccache` | ccache 8 GiB |

`--clean` 只重建 `ofox-out`，源码与缓存不动。

## 不要做

- 不要把 `ofox-src` 换成 macOS 宿主目录的 bind mount —— APFS 大小写不敏感 + FD 上限，会重演之前的 `Case-insensitive filesystems not supported` 和 `too many open files`
- 不要复用 AOSP 16 TWRP minimal 树（与 OrangeFox 14.1 基线不兼容）
- 不要照搬旧 `build3.sh` 的 `SOONG_GOMEMLIMIT=18GiB` / `-j8`（那是完整 AOSP 16 的参数，会 OOM）
- 不要在本地跑等价于 CI `Clean build worktree` 的操作

## 排障

| 现象 | 原因 / 处理 |
|---|---|
| `LFS pointer not materialized` | 重跑 `./scripts/prepare-device-tree.sh`；若下载失败检查 GitHub LFS batch API 连通性。旧仓库不需要也不应该改动 |
| `ERROR: 存在溢出 32 位的镜像地址` | BoardConfig 里 `base + offset` 越界；绝对地址要减去 `--base` 再填 offset |
| `Killed` / Docker VM `unexpected EOF` | 内存不足：Docker VM 设 18 GiB、容器 16 GiB、`BUILD_JOBS=4`，关掉其他大内存应用；仍不稳则考虑改用全虚拟机 |
| `mkbootfs: cannot open directory` | 构建日志里的警告；路线 B 用官方平台片段重建，不依赖该片段，但值得修设备树 |
| 同步中途断 | `sync.sh` 有 4 次重试 + 坏项目清理，直接重跑 `--sync`，已落地项目不重复下载 |
