# PD2415 / OrangeFox 本地增量构建设计

> **阅读提示**：本文是 2026-11-07 的设计记录，文中 `/Users/longmo/...` 是作者开发机的历史路径，用于解释当时的决策与实施过程，**不是使用说明**。其他人构建请以根目录 `README.md` 为准（路径均可通过环境变量覆盖）。

- 日期：2026-11-07
- 状态：**方案 A 已确认；脚手架已落地到新仓库，端到端验收未执行**
- 已确认决策：采用**方案 A（Docker 命名卷）**；GitHub Actions **保留且保持原样**，仅用于发版与回归验证
- 涉及仓库：
  - **新仓库（本仓库）** `/Users/longmo/code/pd2415-local-build` —— 全部本地构建资产，纯本地、无 remote、已 `git init` 未 commit
  - 设备树（旧，只读输入）`/Users/longmo/code/PD2415`（origin `git@github.com:long36708/PD2415.git`，`main` @ `e0ea24a`）
  - CI（旧，完全不动）`long36708/ROTHKO_Twrp`
- 本文档是设计规格，不是实施计划；实施计划另见 `docs/superpowers/plans/`。

---

> ## ⚠️ 约束修订（2026-11-07，用户二次确认，优先级高于本文后续原文）
>
> 用户要求「**本地新建一个仓库，不要影响旧仓库**」。因此：
>
> 1. **两个旧仓库都完全不动**：`PD2415` 仅作只读设备树输入；`ROTHKO_Twrp` 的 workflow 保持原样，不改输入、不做薄封装、不收敛触发、不 commit / push。
> 2. 原决策 **D3「CI 与本地共用唯一一份 `build-core.sh`」作废**。改为本地仓库**自包含**：`manifests/`（pinned manifest + sha256）、`patches/`（2 个补丁）、`scripts/check-boot-offsets.sh`、`scripts/convert.sh` 都是副本；`reference/Recovery Build.yml.snapshot` 是 CI workflow 只读快照。
> 3. 漂移防护改为 `scripts/check-ci-parity.sh`：比对本地配方常量与 CI 快照，**只警告、不阻断**；`README.md` / `docs/LOCAL_BUILD.md` 记录已知的 CI 过期默认值差异。
> 4. §13 的 **Phase 0 与 Phase 4 取消**（两者都要求改 CI 仓库）。剩余工作只有端到端验收。
> 5. 下文中凡出现「修改 `ROTHKO_Twrp`」「CI workflow 改为薄封装」「两边共用 build-core.sh」的措辞，均以本修订为准；§2 的现状调研与 §2.4 的参数差异表仍然有效（它们正是本地需要用正确参数的原因）。
> 6. **实施期调整（2026-11-07）**：为保证旧仓库零写入，新增 `scripts/prepare-device-tree.sh` —— 每次构建前把 `PD2415` 只读 rsync 到工作副本 `/Users/longmo/twrp/device-tree-work`，并通过 **Git LFS batch API 直接下载**真实对象到工作副本（校验 sha256），因此**不需要 git-lfs、不在旧仓库跑 `git lfs pull`**。此外 `sync.sh` 把 GitHub remotes 改写为 SSH，故 `--sync` 时会把宿主 `~/.ssh` 只读挂进容器（镜像需 `openssh-client`，`BUILD_UID` 必须等于宿主 UID）。下文 §2.5 / §6 / §10 / §13 中「装 git-lfs 并 lfs pull」的措辞均以此条为准。
>
> 7. **实施期修复（2026-11-07，第二轮）**：① 镜像首建失败于 `/etc/sudoers.d` 不存在 → 去掉 sudo（命名卷方案本就不需要 `--privileged`），并把 `/fox`、`/ccache` chown 给 build 用户，保证空命名卷挂载后可写。② `prepare-device-tree.sh` 必须**排除 LFS 路径**再 rsync，否则每次把真对象覆盖回 133 字节指针、重复下载 50 MiB；改用 `media.githubusercontent.com`（支持 Range 续传，比签名链接快一倍）并把通过校验的对象缓存到 `/Users/longmo/twrp/lfs-cache/`。③ `sync.sh` 增加 `--repo-url` 指向清华 git-repo 镜像；manifest 仓库**必须常驻**在 `/fox/.pinned-manifest`（持久卷内），`repo init` 后立即删除会让 `repo sync` 无限报 `'/tmp/tmp.XXX' does not appear to be a git repository`。④ `--sync` 容器固定命名 `ofox-sync`，中断时用 `docker rm -f ofox-sync` 清理（只杀宿主 shell 不会停掉容器）。
>
> 8. **实施期修复（2026-11-07，第三轮，首次构建）**：同步已完成（662 项目 / 81 GiB / 0 错误）。① 镜像需 `mkdir -p /fox/out` 并 chown，且要**重建 `ofox-out` 卷**，否则空卷被 root 所有，`.microfactory_Linux_intermediates` 创建失败 → `get_build_var` 失败 → lunch 误报 "Device PD2415 not found"。② **AOSP 14 的 lunch 必须三段** `<product>-<release>-<variant>`：`twrp_PD2415-eng` 报 `Invalid lunch combo`；合法 release 是 **`ap2a`**（`build/release/release_config_map.mk`，24Q2），改为 `lunch twrp_PD2415-ap2a-eng`（`MAKEFILE_NAME=twrp_PD2415-ap2a`），已验证 PLATFORM_VERSION=14 / BUILD_ID=AP2A.240905.003。③ `build/envsetup.sh:185` 引用未初始化的 `BUILD_VAR_CACHE_READY`，`set -u` 会让 lunch 崩；`build-core.sh` 在 `source build/envsetup.sh` 前 `set +u` 且**整个构建阶段不恢复**（`set -e` 仍生效）。
>
> 9. **首次构建结果（2026-11-07 10:33）**：成功，26106/26106 ninja targets，9532 s（2h39m），0 fatal。产物 `PD2415-vendor-boot.img` 严格 134217728 字节，另有 OrangeFox img/zip。结构自检全过：sha256、vendor_boot v4、dtb 543026 字节、`vendor_ramdisk00`=50706112、`vendor_ramdisk01`=57809327。① `sha256sum "$FINAL"` 写的是容器内绝对路径 `/artifacts/...`，宿主 `sha256sum -c` 找不到文件 → 改为在 `$ARTIFACTS_DIR` 内用 basename 生成。② `-j8`（CI 因 4 vCPU 用 `-j4`），ninja 速率从 75/min 提到 354/min。③ 容器内存 16 GiB 不够（AOSP 14 的 `soong_ui` 用 `env -i` 空环境启动 `soong_build`，`SOONG_GOMEMLIMIT` 是 AOSP 16+ 才支持），提到 **20 GiB**，必要时可 `docker update --memory 20g --memory-swap 40g <容器>`。
> 10. **已知未达标项**：设备树 mtime/权限抖动已消除（rsync dry-run 0 差异、`device tree unchanged; skipping install` 生效），但**每次 `make` 仍会重跑 soong 全量 Android.bp 分析**（`out/release_config_entrypoint.scl was modified, regenerating...` + `regenerate globs shard`，约 70–80 分钟、峰值 ~18 GiB RSS）。所以「增量 5–20 min」在本轮未实现；主 ninja 编译是增量的，soong 分析不是。已确认 `out/build-twrp_PD2415.ninja`(924 MB) 内含 `build vendorbootimage: phony ...`，拟加「源码/设备树无变化时直接 `ninja -f` 主文件」快速路径绕过 soong_ui，待验证。
>
> 实际目录结构与权威说明见仓库根目录 `README.md`。

---

## 1. 目标与非目标

### 目标

1. 消除「每次构建重新拉取 ~85 GiB 源码」的开销：源码树、`out/`、`ccache` 全部持久保留在本机 Linux 侧。
2. 日常迭代从 CI 的 1.5–3 h 降到 **5–20 min**。
3. 本地产物与 CI 产物等价（同为 `vendorbootimage` → 路线 B 重组 → 128 MiB 可刷 `vendor_boot.img`）。
4. 全部本地构建资产集中在**一个新建的本地仓库**，两个旧仓库零改动；用只读快照 + `check-ci-parity.sh` 让 CI 与本地的配方漂移可见。CI 保持原样继续做发版/回归。

### 非目标（明确不做）

- 跨机器 / 跨网络缓存分发
- 自托管 GitHub Actions runner
- GUI 或可视化构建面板
- 复用 `/Users/longmo/twrp/aosp-16`（基线不同，见 §2.3）
- 为本地构建加 swap（24 GiB 内存 + CI 低内存参数足够；实测吃紧时再加）
- 自动 commit / push 任何仓库

---

## 2. 现状与约束（调研结论）

### 2.1 本机环境

| 项 | 实测值 |
|---|---|
| 机型 / 架构 | Mac, `x86_64`, 8 vCPU |
| 内存 | 24 GiB |
| 磁盘 | 976 GiB 总，**598 GiB 可用** |
| 系统 | macOS 15（darwin 24.4.0） |
| Docker | Desktop 28.3.2 已装，`/Applications/Docker.app`；**daemon 当前未运行** |
| 其他 VM 工具 | UTM / Lima / Podman / Multipass 均未安装 |
| brew | `/usr/local/bin/brew` 可用 |
| git-lfs | **未安装** |
| APFS 卷 | 全部为 Case-insensitive（含外接 MS201 数据卷） |

### 2.2 CI 现状（ROTHKO_Twrp）

`OrangeFox Build` workflow（`workflow_dispatch`，`ubuntu-24.04`，360 min）：

- 同步：`SYNC_METHOD=pinned`，使用 `manifests/orangefox-fox_14.1-pinned.xml`（**662 个项目**，sha256 校验通过，本地副本校验 OK），`repo init --depth=1 -u file://<临时 git 仓库>`，`repo sync -c -j4 --no-clone-bundle --no-tags --optimized-fetch`，带 `recover_bad_projects` 坏项目清理与 4 次重试
- 补丁：`patches/orangefox-build-make.patch` → `build/make`，`patches/orangefox-vendor-twrp.patch` → `vendor/twrp`；校验 `BUILD_BROKEN_PLUGIN_VALIDATION`、`Fox_Before_Recovery_Image` 两个 marker
- 设备树：`rsync -a --delete --exclude .git` 装入 `DEVICE_PATH`，并 `chmod +x *.sh`
- 编译前：`check-boot-offsets.sh` 静态校验 `base + offset < 2^32`
- 编译：`lunch <MAKEFILE_NAME>-eng` → `printconfig`（生成 `/tmp/<device>/fox_env.sh`）→ `make <BUILD_TARGET> -j$(nproc)`
- 产物：虚拟 A/B 设备无 `recovery.img`；**路线 B** 用 `prebuilt/vendor_ramdisk/platform.cpio.lz4` + 构建出的 `vendor_ramdisk01` + dtb + bootconfig 重组，追加 AVB hash footer，得 `<DEVICE_NAME>-vendor-boot.img`
- 收尾：`Clean build worktree` 恒执行 `rm -rf "$ORANGEFOX_TOP"`，这是 CI 每次必须重拉源码的直接原因

### 2.3 之前本地尝试的失败链（`/Users/longmo/twrp/`）

已有 `Dockerfile`、`start.sh`、`sync.sh`、`build.sh`/`build2.sh`/`build3.sh`、`build-image.sh`、`aosp-16`(97 G)、`aosp-out.img`(200 GiB 稀疏)、`aosp-cs.sparsebundle`、`fetch-tarball.sh` / `land-ustc.sh` / `land-all-ustc.sh` 及 build1~4 日志。

| 日志 | 现象 | 根因 |
|---|---|---|
| build1 | `Case-insensitive filesystems not supported`；容器仅 7.66 GiB | 源码从 macOS APFS bind mount 进容器 |
| build2 | soong glob `too many open files`、aidl 空指针 panic，15 分钟后失败 | 同上：Docker Desktop virtiofs/FUSE 层无法承受 AOSP 百万小文件 |
| build3 | `Killed`，2 h 后失败 | soong 单进程 ~16.1 GiB RSS，容器 16 GiB 被 OOM kill |
| build4 | `error waiting for container: unexpected EOF` | 容器申请 18 GiB，Docker VM 仅 ~21.5 GiB 且其他容器占约 2 GiB → VM 崩溃 |

**判读**：那次跑的是**完整 AOSP 16 TWRP minimal 树**（日志里出现 SystemUI、aconfig 全量模块，lunch 目标 `twrp_PD2415-trunk_staging-eng`），而 CI 用的是 **OrangeFox 14.1 最小树**，CI 在 16 GiB RAM + 12 GiB swap、`GOMEMLIMIT=3GiB`、`GOGC=20` 下即可跑通。因此上述失败**不能证明本地构建不可行**，只证明「host bind mount + 完整 AOSP 16 + 高并行」这条组合不可行。

旧记忆中「Mac 上无法构建」指的是**原生 macOS**（AOSP 16 无 darwin 支持，clang prebuilt 仅 `linux-x86`）；通过 Linux 容器/VM 可绕开，这是本方案成立的前提。

同步侧也曾因 GitHub HTTPS 不稳，被迫用 USTC 镜像 + gh-proxy tarball + 手工拼 `.repo/project-objects` 对象库，未完成干净同步。

### 2.4 CI 默认参数与本地设备树不一致（必须修正）

| 项 | CI 当前默认值 | 本地 `PD2415` 实际值 | 影响 |
|---|---|---|---|
| `DEVICE_TREE_URL` | `https://github.com/long36708/device_vivo_pd2415_twrp` | `git@github.com:long36708/PD2415.git` | ⚠️ 已克隆确认：该仓库 **`main` 无任何提交、空仓库**。CI 若用默认值会装入空设备树 |
| `DEVICE_PATH` | `device/vivo/pd2415` | `device/VIVO/PD2415` | ext4 区分大小写，是两条不同路径 |
| `MAKEFILE_NAME` | `twrp_pd2415-ap2a` | `twrp_PD2415` | 本地 lunch 目标为 `twrp_PD2415-eng`；`ap2a` 仅见于旧提交 `5a6831a` |
| `DEVICE_NAME` | `pd2415` | `PD2415`（`PRODUCT_DEVICE`） | 决定 `out/target/product/PD2415`、`/tmp/PD2415/fox_env.sh`、`FOX_BUILD_DEVICE`、产物名 |
| `BUILD_TARGET` | `vendorbootimage` | 同 | ✅ 一致。不是 `recoveryimage`，不是 `trunk_staging` |
| JDK / base | openjdk-17 / ubuntu-24.04 | 同 | ⚠️ 现有本地 `Dockerfile` 是 **ubuntu 22.04 + JDK 21**（给 AOSP 16 写的），不可照抄 |

本地树还缺少 CI 里可选的文件：`package-vendor-boot.sh`、`recovery/prepare-ramdisk.sh`、`apply-patches.sh`、`omni.dependencies` / `twrp.dependencies`、`prebuilt/recovery_modules/`。因此：

- 打包走 **CI 路线 B**（不是路线 A，也不是直接采用 AOSP 产物的路线 C）
- payload 自检走 CI 中「无 `modules_dir`」分支：跳过 essential 模块比对，仍检查 `ramdisk-files.txt` 与 header；真正的兜底是路线 B 的片段 ≥64 KiB 校验
- `Sync Device Dependencies` 步骤在本地为空操作

路线 B 中硬编码的 `pd2415`（dtb 回退路径、产物名）、`part_size=134217728`、`avb_salt` 需要参数化；数值本身与本地 BoardConfig 一致：

```
BOARD_KERNEL_BASE := 0x80000000
BOARD_KERNEL_PAGESIZE := 4096
BOARD_MKBOOTIMG_ARGS := --header_version 4 --kernel_offset 0x00000000
    --ramdisk_offset 0x24b00000 --tags_offset 0x07c80000 --dtb_offset 0x07c80000
BOARD_VENDOR_BOOTIMAGE_PARTITION_SIZE := 134217728   (定义于 88 行与 125 行，重复但同值)
```

`check-boot-offsets.sh BoardConfig.mk` 已在本地实测通过（4 个 `base + offset` 均 < 2^32）。

### 2.5 Git LFS 指针（会导致坏包，必须前置处理）

`prebuilt/vendor_ramdisk/platform.cpio.lz4` 在工作区中是 **133 字节的 Git LFS 指针**，真实对象 50,706,112 字节：

```
version https://git-lfs.github.com/spec/v1
oid sha256:b8d6bf107e1618ee0c82df83b0f44a0b5a282cc07b21ce89183982641e7d3749
size 50706112
```

`.gitattributes` 只对该文件声明 `filter=lfs`；全树扫描确认仅此 1 个指针文件。CI 的 `Fetch device tree` 步骤会执行 `git lfs pull`，本机因未装 git-lfs 而**不会**自动落地。若直接 rsync，路线 B 会拿 133 字节「平台片段」打包，产物结构自检会失败，或刷入后卡 logo。

实测：`https://github.com/long36708/PD2415.git/info/lfs/objects/batch` POST 返回 **HTTP 200 / 0.9 s**，LFS 对象可取。

### 2.6 网络实测（从本机）

| 目标 | 结果 | 用途 |
|---|---|---|
| `git@github.com` SSH | `Hi long36708!` 认证成功 | GitHub 系 remote 改写为 SSH |
| `https://github.com` | 200 / 8.0 s（慢、易断） | 不作大流量通道 |
| `https://android.googlesource.com` | 200 / 5.6 s | 改用 USTC 镜像 |
| `https://gitlab.com` | 301 / 1.0 s | OrangeFox 项目直连 |
| `https://storage.googleapis.com` | 400（可达） | `repo` 引导程序 |
| `https://mirrors.tuna.tsinghua.edu.cn` | 200 / 0.5 s | 备用镜像 |
| `mirrors.ustc.edu.cn/aosp` | 已在旧脚本中验证可用 | AOSP 项目主镜像 |
| GitHub LFS batch API | 200 / 0.9 s | LFS 对象拉取 |

`git config --global` 无代理设置；`core.autocrlf=input`。

---

## 3. 决策

| # | 决策 | 理由 |
|---|---|---|
| D1 | 源码树 / `out/` / `ccache` 全部放在 **Docker VM 内的 ext4 命名卷**，绝不 bind mount 到 macOS 宿主 | 修掉 build1/2 的大小写与 FD 上限问题；原生 ext4 性能；不需要 loop 挂载，也就不需要 `--privileged` |
| D2 | 采用 **Docker Desktop + 命名卷**（方案 A），不上全虚拟机 | 复用已装的 Docker 与既有脚本，改动最小；若 VM 仍不稳，换全虚拟机时 `build-core.sh` 无需改动 |
| D3（**已修订**） | 构建配方放在**新本地仓库** `pd2415-local-build/scripts/build-core.sh`，自包含、只供本地使用；CI workflow 完全不动 | 用户要求「不要影响旧仓库」；用只读快照 + `check-ci-parity.sh` 让漂移可见，而非共用文件 |
| D4 | 源码**一次性同步后永久保留**，只有主动升级 OrangeFox 基线才 `repo sync` | 这是「不再每次重拉源码」的核心 |
| D5 | 本地基线用 **OrangeFox 14.1 pinned manifest**，不复用本地 97 GiB `aosp-16` | 设备树 `vendorsetup.sh` 依赖 `bootable/recovery/orangefox_defaults.go` / `orangefox.mk` 与 `FOX_MAINTAINER_PATCH_VERSION`，属 OrangeFox 14.1 专用；`aosp-16` 是 AOSP 16 TWRP minimal，基线不兼容 |
| D6 | 本地参数以 `PD2415` 仓库为准（大写路径、`twrp_PD2415-eng`、`PD2415`）；CI 默认值一并修正 | 见 §2.4，CI 当前指向空仓库且参数全过期，不改则「回归基线」无意义 |
| D7 | 编译环境对齐 CI 的**低内存参数**（`-j4`、`GOMEMLIMIT=3GiB`、`GOGC=20`、`OF_LOW_MEMORY_BUILD=1`） | CI 已在 16 GiB RAM + swap 上验证；本机 24 GiB 足够，照搬 build3 的 18 GiB/`-j8` 会重演崩溃 |
| D8 | 同步前做 **LFS 预检**，不满足即硬失败 | 见 §2.5 |
| D9 | CI 的 `Clean build worktree` 保留（ephemeral runner 需要），本地**永不清理** | 清理策略归各调用方，不进 `build-core.sh` |

---

## 4. 架构

```
macOS  x86_64 / 8C / 24 GiB / 598 GiB 可用
└─ Docker Desktop VM   ext4, disk 200 GiB, RAM 18 GiB, CPU 8
   ├─ volume fox-src      → /fox             OrangeFox 14.1 源码树  ~85 GiB  【永久】
   ├─ volume fox-out      → /fox/out         增量 out/              ~40 GiB  【永久】
   ├─ volume fox-ccache   → /ccache          ccache 8 GiB                  【永久】
   └─ container ubuntu:24.04 (--memory 16g, --ulimit nofile=1048576, 无 --privileged)
        ├─ /builder       bind :ro   pd2415-local-build（脚本 / 补丁 / manifest） ~1 MB
        ├─ /device-tree   bind :ro   /Users/longmo/code/PD2415            ~60 MB
        └─ /artifacts     bind :rw   产物输出
```

**边界规则**：大树不出 VM；只有小文件跨 macOS ↔ Linux 边界，virtiofs 开销可忽略。`out/` 单独一个卷，便于 `--clean` 只重建输出而保留源码与 ccache。

设备树 rsync 需额外排除 `docs/`（本规格文档所在目录），避免设计文档被拷进 Android 源码树。

---

## 5. 组件与接口

| 组件 | 位置 | 职责 | 依赖 |
|---|---|---|---|
| `scripts/build-core.sh` | `pd2415-local-build`（新仓库） | 本地构建配方：补丁 → 装设备树 → 偏移校验 → lunch/printconfig → 编译 → payload 自检 → 路线 B 打包 → 收产物 | 环境变量输入 |
| `scripts/sync.sh` | `pd2415-local-build`（新仓库） | 一次性 `repo init` + 镜像改写 + 带重试的 `repo sync` | 本仓库 `manifests/` 的 pinned manifest、sha256、`patches/` |
| `scripts/local-build.sh` | `pd2415-local-build`（新仓库） | 宿主侧：起容器、挂 3 个卷、LFS 预检、调 `build-core.sh`、收产物 | Docker、设备树只读路径 |
| `scripts/check-boot-offsets.sh` | `pd2415-local-build`（CI 副本） | 编译前静态校验偏移 | BoardConfig.mk |
| `scripts/convert.sh` | `pd2415-local-build`（CI 副本） | 依赖文件转 local_manifest | — |
| `scripts/check-ci-parity.sh` | `pd2415-local-build`（新增） | 只读比对本地配方常量与 CI workflow 快照，只警告 | `reference/Recovery Build.yml.snapshot` |
| `reference/Recovery Build.yml.snapshot` | `pd2415-local-build`（CI 只读快照） | 配方基线，供 parity 比对；**不修改 CI 仓库** | — |
| `Dockerfile` | `pd2415-local-build`（新仓库根目录） | `ubuntu:24.04` + `openjdk-17` + CI 的 apt 包列表 + `repo` + `git-lfs` | — |

### `build-core.sh` 输入（全部环境变量，无隐含默认值）

```
FOX_TOP            源码根 /fox（ofox-src 命名卷）
BUILDER_DIR        新仓库在容器内的只读挂载点 /builder
DEVICE_TREE_DIR    设备树来源目录（已解析 LFS）
DEVICE_PATH        device/VIVO/PD2415
MAKEFILE_NAME      twrp_PD2415
DEVICE_NAME        PD2415
BUILD_TARGET       vendorbootimage
ARTIFACTS_DIR      产物输出目录
CCACHE_DIR         /ccache
```

`MANIFEST_BRANCH=14.1`、`JAVA_VERSION=17`、`FOX_SYNC_REVISION=11e4406…1fa7` 属于 `sync.sh` / `Dockerfile` 的输入，不进入 `build-core.sh`。

### `build-core.sh` 输出

```
<ARTIFACTS_DIR>/PD2415-vendor-boot.img       最终可刷镜像（严格 134217728 字节）
<ARTIFACTS_DIR>/PD2415-vendor-boot.img.sha256
<ARTIFACTS_DIR>/build-info.md               设备树 commit、manifest sha256、全部参数
<ARTIFACTS_DIR>/orangefox-build.log
```

### `local-build.sh` 命令

```bash
./local-build.sh            # rsync 设备树 → 增量编译 → 产物
./local-build.sh --clean    # 只清 fox-out 卷，源码与 ccache 保留
./local-build.sh --sync     # 仅主动升级 OrangeFox 基线时使用
./local-build.sh --shell    # 进容器排查
```

---

## 6. 数据流

```
[一次性] pinned manifest + sha256
   → repo init(file://) → 镜像改写 → repo sync(重试+坏项目清理)
   → 2 个补丁 + marker 校验 → /fox（fox-src 卷，永久）

[每次构建]
本地 PD2415 (git lfs pull 后)
   → LFS 预检（≥1 MiB 且 sha256 == b8d6bf10…3749）
   → rsync --delete --exclude .git --exclude docs → /fox/device/VIVO/PD2415
   → chmod +x *.sh
   → check-boot-offsets.sh
   → build-core.sh 编译（out/ 与 ccache 命中，只重编变化部分）
   → 路线 B 重组 + AVB footer → PD2415-vendor-boot.img
   → artifacts/
```

---

## 7. 构建参数（与 CI 完全一致）

```
基础镜像 ubuntu:24.04 · openjdk-17-jdk-headless
apt: bc bison build-essential ccache cpio curl device-tree-compiler flex g++-multilib
     gcc-multilib git git-lfs gnupg gperf imagemagick lib32ncurses-dev lib32readline-dev
     lib32z1-dev libelf-dev liblz4-tool libncurses-dev libsdl1.2-dev libssl-dev libxml2
     libxml2-utils lz4 openjdk-17-jdk-headless pngcrush python-is-python3 python3
     ripgrep rsync schedtool squashfs-tools unzip xsltproc zip zlib1g-dev

ALLOW_MISSING_DEPENDENCIES=true  FOX_BUILD_DEVICE=PD2415
FOX_AB_DEVICE=1  FOX_VIRTUAL_AB_DEVICE=1
OF_FORCE_PREBUILT_KERNEL=1  OF_LOW_MEMORY_BUILD=1
GOMEMLIMIT=3GiB  GOGC=20  _JAVA_OPTIONS=-Xmx3g
USE_CCACHE=1  CCACHE_EXEC=/usr/bin/ccache  CCACHE_COMPILERCHECK=content
CCACHE_COMPRESS=true  CCACHE_MAXSIZE=8G

lunch twrp_PD2415-eng → printconfig（生成 /tmp/PD2415/fox_env.sh）
make vendorbootimage -j4
```

`-j4` 起步（与 CI 的 `nproc=4` 已验证值一致），稳定后再试 `-j6`。**不使用** `SOONG_GOMEMLIMIT=18GiB`、`-j8`、`mka recoveryimage`、`trunk_staging`。

---

## 8. 一次性同步细节

1. `sha256sum --check --strict` 校验 `orangefox-fox_14.1-pinned.xml`
2. 复制为临时 git 仓库的 `default.xml`，`git init/commit`，`repo init --depth=1 -u file://… -b main -m default.xml`
3. 镜像改写：

| remote | 改写 |
|---|---|
| `aosp` (`https://android.googlesource.com`) | `https://mirrors.ustc.edu.cn/aosp` |
| `github` / `TeamWin` / `LineageOS` / `nebrassy` | `git@github.com:`（`git config --global url."git@github.com:".insteadOf "https://github.com/"`） |
| `orangefox` (`https://gitlab.com/OrangeFox`) | 直连 |

4. `repo sync -c -j4 --retry-fetches=3 --no-clone-bundle --no-tags --optimized-fetch`，最多 4 次，失败时按 CI 的 `recover_bad_projects` 删除坏项目工作树与 `.repo/projects|project-objects` 后重试
5. 幂等应用 2 个补丁（`git apply --reverse --check` 判已打过，`--check` 判可打），校验 `BUILD_BROKEN_PLUGIN_VALIDATION` 与 `Fox_Before_Recovery_Image` marker
6. 同步完成后**不再执行 `repo sync`**，除非显式 `--sync`

---

## 9. 资源预算

| 资源 | 预算 | 说明 |
|---|---|---|
| 磁盘 | 源码 85 + out 40 + ccache 8 + 开销 ≈ **140 GiB**；Docker VM disk 设 **200 GiB** | 598 GiB 可用，无需删除 `aosp-16`；可选清掉其 36 个 `tmp_pack_*` 垃圾文件（约 42 GiB） |
| 内存 | Docker Desktop VM **18 GiB**，容器 `--memory 16g`，留 6 GiB 给 macOS | 构建时关闭其他大内存应用；CI 在 16 GiB + 12 GiB swap 已跑通 |
| CPU | 8 vCPU，`-j4` | — |
| 时间 | 首次同步 2–4 h（一次性）；首次编译 40–90 min；之后 **5–20 min** | `out/` + ccache 双持久化 |

---

## 10. 错误处理与验证

### 编译前（廉价失败）

- `check-boot-offsets.sh`：偏移溢出会在 ninja 最后一个 target 才暴露（曾白跑 45 min）
- LFS 预检：文件 ≥ 1 MiB 且 sha256 等于指针 oid，否则硬失败并提示 `brew install git-lfs && git lfs pull`
- manifest sha256、补丁 marker、`BOARD_*_PARTITION_SIZE` 与 `part_size` 一致性

### 编译中

- 完整日志写 `<ARTIFACTS_DIR>/orangefox-build.log`
- 失败自动摘取 `FAILED:` 段、常见错误关键字、产物尺寸、BoardConfig 关键行（复用 CI 的 `Diagnose build failure`）

### 编译后（结构自检，CI 已实现，直接复用）

- `vendor boot image header version: 4`
- dtb 段非空
- 每个 `vendor_ramdisk*` 片段 ≥ 65536 字节，`vendor_ramdisk01` 必须存在
- 最终镜像严格 134217728 字节
- sha256 + `build-info.md`

### 验收三步

1. `--sync` 只同步不编译 → 662 项目、补丁 marker、`/fox` 约 85 GiB
2. 首次完整构建 → 与 CI 最近一次 Release 产物做尺寸 / header / 片段数对比
3. **不改任何文件再构建一次** → 增量耗时 < 20 min，且产物一致

---

## 11. CI 与本地的一致性保证（按新约束修订）

CI 仓库保持原样，因此**不共用文件**，改为让漂移可见：

- 本地配方只在 `scripts/build-core.sh`；CI 配方仍在它自己的 workflow 里，两者互不引用
- `reference/Recovery Build.yml.snapshot` 保存 CI workflow 的只读快照；`scripts/check-ci-parity.sh` 比对 `--base`、`--ramdisk_offset`、`PART_SIZE`、`AVB_SALT`、`GOMEMLIMIT`、`GOGC`、ccache 上限，只警告不阻断
- 新仓库 `manifests/` 与 `patches/` 是 CI 对应文件的副本（含 sha256 校验），保证本地用的是同一批 revision 与补丁
- `build-info.md` 每次记录设备树 commit SHA、全部输入参数与配方来源，可与 CI 的 `Report source versions` 交叉核对
- **已知预期差异**：CI 默认 `DEVICE_TREE_URL` 指向 0 提交的空仓库、`DEVICE_PATH` 用小写 `device/vivo/pd2415`、`MAKEFILE_NAME=twrp_pd2415-ap2a`；本地用 `device/VIVO/PD2415`、`twrp_PD2415-eng`、`PD2415`
- 若本地修了 CI 也需要的 bug，需**单独、经确认**地改 `ROTHKO_Twrp`；本仓库不写入它
- CI 保留 `Clean build worktree`（ephemeral runner），本地永不清理

---

## 12. 风险与回退

| 风险 | 触发条件 | 处理 |
|---|---|---|
| Docker Desktop VM 内存压力下崩溃 | 容器申请接近 VM 总量 | VM 设 18 GiB、容器 16 GiB、`-j4`、关闭其他应用；仍不稳则换 UTM/VMware 全虚拟机，`build-core.sh` 不变 |
| GitHub 大包传输中断 | 一次性同步期间 | SSH + USTC 镜像 + 4 次重试 + 坏项目清理；失败可重跑，已落地项目不重复下载 |
| LFS 未落地导致 133 字节平台片段 | 装了新机器或换工作区 | 预检硬失败，不给构建机会 |
| CI 与本地参数漂移 | 两边各自演进 | `reference/` 只读快照 + `scripts/check-ci-parity.sh` 定期比对（只警告）+ `build-info.md` 记录配方来源；需同步时经确认单独改 CI |
| 设备树 `docs/` 被 rsync 进源码树 | 实施时忘记 exclude | `--exclude docs` 写入 `build-core.sh` 的 rsync 命令 |
| `BOARD_VENDOR_BOOTIMAGE_PARTITION_SIZE` 重复定义 | BoardConfig 88 / 125 行 | 值相同、无害；可作为附带清理，不作为前置条件 |

**回退**：本地方案完全独立于 CI；Phases 0–3 期间 CI 保持可出包，任何时候本地失败都不影响发版。

---

## 13. 分阶段实施

| Phase | 内容 | 验收 |
|---|---|---|
| ~~0~~ | **已取消**：原计划要改 CI workflow 与两个旧仓库，与「不要影响旧仓库」冲突 | — |
| 1（脚手架） | 新建 `pd2415-local-build`、复制自包含资源、写 Dockerfile 与全部脚本、修正两份文档 | **已完成**：仓库已 `git init`，两个旧仓库 `clean` 且零改动 |
| 1（验收） | 启动 Docker、调 Resources、`docker build`、装 git-lfs 并 `git lfs pull`、一次性 `--sync` | 662 项目、marker 齐、`/fox` ≈ 85 GiB、LFS 文件 50,706,112 字节 |
| 2 | 本地首构建 + 与 CI 产物对比 | 结构自检全过 |
| 3 | 第二次构建验证增量 | < 20 min，产物一致 |
| ~~4~~ | **已取消**：原计划要收敛 CI 触发策略，需改 CI 仓库 | — |

剩余工作只有 Phase 1（验收）～3，全部发生在新仓库与 Docker 卷内；**两个旧仓库零改动**。新仓库目前未 commit，是否提交由用户决定。

---

## 14. 附：关键常量

```
pinned manifest   manifests/orangefox-fox_14.1-pinned.xml (662 projects)
manifest sha256   7262c93f87eaecaa11e6cfde06a7be22b4bb81697d94e74c8c01500ab90a3f60
sync revision     11e4406b2bd1de939a26b6bfbad7e371cc3b1fa7
OFRP revision     fd98f33a722bd0bd52034f170bb91e2862654d6b (bootable/Recovery, fox_14.1)
LFS oid           b8d6bf107e1618ee0c82df83b0f44a0b5a282cc07b21ce89183982641e7d3749
LFS size          50706112
vendor_boot size  134217728
base              0x80000000
avb_salt          aee087a5be3b982978c923f566a94613496b417f2af592639bc80d141e34dfe7
```
