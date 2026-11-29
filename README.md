# pd2415-local-build

PD2415 / OrangeFox 14.1 的**本地增量构建**工具仓库。目的：不再每次通过 GitHub Actions 重新拉取 ~85 GiB 源码。

## 与旧仓库的关系

这个仓库是**完全独立的新本地仓库**，不改动、不提交、不推送任何既有仓库：

| 仓库 | 角色 | 本仓库对它做什么 |
|---|---|---|
| `long36708/PD2415`（设备树，同级克隆） | 构建输入 | **只读**；`prepare-device-tree.sh` 先复制到 `$WORK_ROOT/device-tree-work`，原仓库绝不写入 |
| `long36708/ROTHKO_Twrp`（GitHub Actions） | 继续做发版 / 回归 | **完全不修改**，workflow 保持原样 |
| 本仓库 | 本地构建配方 + 工具 | 自包含：manifest、补丁、校验脚本都是副本 |

因为 CI 仓库不能改，「CI 与本地共用一份 `build-core.sh`」不成立。替代方案：

- `reference/Recovery Build.yml.snapshot` 是 CI workflow 的只读快照，作为配方基线
- `scripts/check-ci-parity.sh` 比对本地配方常量与该快照，让漂移**可见**（只警告，不阻断构建）
- 若要把本地修复同步回 CI，需要单独、经确认地改动 CI 仓库 —— 不在本仓库职责内

> CI 的默认参数当前是过期的（`DEVICE_TREE_URL` 指向一个 0 提交的空仓库、路径用小写 `device/vivo/pd2415`）。本仓库使用正确参数：`device/VIVO/PD2415`、`twrp_PD2415-ap2a-eng`（AOSP 14 要求三段式 lunch，`ap2a` 是 24Q2 release）、`PD2415`。所以 parity 检查里这几项会显示为差异，属**预期**。
>
> 完整的 CI 步骤对照见 [`docs/CI_PARITY.md`](docs/CI_PARITY.md)（30 个步骤 + 全部编译时补丁）。

## 目录

```
Dockerfile                         Ubuntu 24.04 + JDK17 构建镜像
scripts/
  local-build.sh                   宿主侧编排（--sync / --clean / --shell / --parity / 默认构建）
  prepare-device-tree.sh           只读复制设备树 + 下载/缓存 LFS 对象到工作副本
  build-core.sh                    容器内构建配方
  sync.sh                          一次性 repo sync
  check-boot-offsets.sh            编译前偏移静态校验（CI 副本）
  convert.sh                       依赖文件转 local_manifest（CI 副本）
  check-ci-parity.sh               只读比对本地配方与 CI 快照
  lib/common.sh                    共享工具
  tests/                           preflight 回归测试
manifests/                         orangefox-fox_14.1-pinned.xml + sha256
patches/                           2 个 OrangeFox 源码补丁
reference/                         CI workflow 只读快照
docs/
  LOCAL_BUILD.md                   使用与排障
  CI_PARITY.md                     CI 步骤 ↔ 本地实现逐项对照
  superpowers/specs/               设计规格
  superpowers/plans/               实施计划
```

## 前置条件（其他人必读）

1. **设备树**：本仓库不含设备树。把 `long36708/PD2415` 克隆到本仓库的**同级目录**，得到 `<parent>/PD2415/`（也可用 `DEVICE_TREE_SOURCE` 指向任意位置）。构建全程只读它。
2. **Docker Desktop**：建议 16 GiB+ 内存、48 GiB swap、100 GiB+ 可用磁盘。源码/out/ccache 放在 Docker 命名卷（VM 内原生 ext4），**不要** bind mount 到 macOS APFS。
3. **GitHub SSH**：`--sync` 会把 GitHub 远程改成 SSH 并只读挂载 `~/.ssh`，先确认 `ssh -T git@github.com` 能认证。
4. **厂商固件（可选）**：`overrides/prebuilt/` 下的 platform 片段与 dtb 是从设备官方分区 dump 的固件，因版权不入库；缺失时脚本会跳过，构建使用设备树自带的 16.1 版 LFS 片段（仍能编译）。要复刻作者本机的 17.2 适配镜像，从自己的设备提取这两个文件放到该目录（sha256 须匹配 `overrides/SHASUMS`，获取方法见该文件的注释）。

## 快速开始

```bash
# 0. 克隆本仓库 + 同级克隆 PD2415 设备树；启动 Docker Desktop。

# 1. 构建镜像（一次）。BUILD_UID 必须等于宿主 UID。
docker build --build-arg BUILD_UID=$(id -u) --build-arg BUILD_GID=$(id -g) \
  -t ofox-build:14.1 .

# 2. 一次性同步源码（约 2–4h，仅此一次）
./scripts/local-build.sh --sync

# 3. 日常增量构建（实测 3–5 min）
./scripts/local-build.sh
```

默认路径都可用环境变量覆盖：`DEVICE_TREE_SOURCE`（设备树）、`WORK_ROOT`（工作副本与产物根目录，默认 `$TMPDIR/pd2415-orangefox`，其中含 `device-tree-work/` 与 `artifacts/`）、`ARTIFACTS`、`SRC_VOL`/`OUT_VOL`/`CCACHE_VOL`（Docker 卷名）。

产物落在 `$ARTIFACTS`（默认 `$TMPDIR/pd2415-orangefox/artifacts/`）：`PD2415-vendor-boot.img`（严格 128 MiB）、`.sha256`、`OrangeFox-*.img`、`OrangeFox-*.zip`、`build-info.md`、`orangefox-build.log`。

**增量为什么这么快**：设备树无变化时跳过 `make`/soong_ui 的全量 Android.bp 分析（AOSP 14 上每次约 70–80 min），直接
`ninja -f out/combined-twrp_PD2415.ninja vendorbootimage -j8`。若改了源码、升级了 OrangeFox 基线或改过 `Android.bp`，
用 `FORCE_FULL_BUILD=1 ./scripts/local-build.sh`（或 `--clean`）走完整路径。

## 关键约束

- 源码树 / `out/` / `ccache` 在 Docker **命名卷**（VM 内原生 ext4）：`ofox-src`、`ofox-out`、`ofox-ccache`。绝不 bind mount 到 macOS APFS（大小写不敏感 + FD 上限，曾导致构建失败）。
- 不复用 AOSP 16 TWRP minimal 树（与 OrangeFox 14.1 基线不兼容）。
- `prebuilt/vendor_ramdisk/platform.cpio.lz4` 是 Git LFS 指针（真实对象 50,706,112 字节）。`prepare-device-tree.sh` 通过 LFS batch API 直接下载到工作副本并校验 sha256，因此**无需安装 git-lfs、无需在旧仓库执行 `git lfs pull`**。
- 设备树工作副本 `$WORK_ROOT/device-tree-work` 每次构建前从 `PD2415` 重新 rsync（幂等），改了设备树直接构建即可生效。
- `overrides/prebuilt/` 下的 platform 片段与 dtb 是**从设备官方分区 dump 的厂商固件**（非 OrangeFox 代码），因版权与体积不纳入 git；`overrides/SHASUMS` 记录了它们的 sha256。自行构建时需从自己的设备提取并放到该目录，sha256 必须与 SHASUMS 一致。
- 用 CI 的低内存参数，但并行度按本机调整：`-j8`（CI 因 4 vCPU 用 `-j4`）、`GOMEMLIMIT=3GiB`、`GOGC=20`、`OF_LOW_MEMORY_BUILD=1`、`OF_BUILD_JOBS`/`NINJA_ARGS`/`SOONG_UI_NINJA_ARGS`。
- 容器内存 **20 GiB**：AOSP 14 的 `soong_ui` 用 `env -i` 空环境启动 `soong_build`，`GOMEMLIMIT`/`SOONG_GOMEMLIMIT` 都传不进去，冷分析峰值约 17–18 GiB。运行中可用 `docker update --memory 20g --memory-swap 40g <容器>` 提高限额。

## 状态

仓库已 `git init`，**尚未 commit**（提交时机由你决定）。未配置 remote，纯本地。
