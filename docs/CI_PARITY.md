# CI ↔ 本地 构建步骤对照表

对照对象：`reference/Recovery Build.yml.snapshot`（GitHub Actions，workflow `OrangeFox Build`）。
本地实现：`scripts/{local-build,sync,build-core,prepare-device-tree}.sh` + `Dockerfile`。

图例：✅ 已实现并验证 ｜ ➖ 环境层，本地由 Docker 等价替代 ｜ 🔶 有意偏离（已说明） ｜ ❌ 未实现（有意）

## 主 job：build

| # | CI 步骤 | 本地实现 | 状态 |
|---|---|---|---|
| 1 | Display Run Parameters | `build-info.md` + 构建日志 | 🔶 信息用途，字段等价 |
| 2 | Check Out builder | 本地仓库自身 | ✅ |
| 3 | Free disk space (slimhub) | 不需要：源码/out/ccache 在 3 个独立命名卷 | ➖ |
| 4 | Install host packages | `Dockerfile` apt 列表**逐项一致**（仅多 `openssh-client`） | ✅ |
| 5 | Fetch device tree + `git lfs pull` | `prepare-device-tree.sh`：只读 rsync + LFS media URL 下载 + sha256 校验 + 缓存 | ✅ |
| 6 | Report source versions | `build-info.md`：builder commit + device tree commit | ✅ |
| 7 | Setup build swap (12 GiB) | Docker Desktop VM 自带 48 GiB swap | ➖ |
| 8 | Check runner capacity | 不适用；VM 22 GiB / 583 GiB 可用 | ➖ |
| 9 | Restore / Configure compiler cache | `ofox-ccache` 卷 + `ccache -M/-z`，结束时 `ccache -s` | 🔶 上限 8G（CI 3G），`--parity` 会提示 |
| 10 | Install repo tool | `Dockerfile` 内置 repo launcher | ✅ |
| 11 | Sync OrangeFox sources | `sync.sh`：pinned manifest + sha256 + `recover_bad_projects` + 4 次重试 + 心跳日志 | 🔶 未实现 `SYNC_METHOD=sync-script` 兜底分支 |
| 12 | Apply OrangeFox setup patches | `build-core.sh apply_patch`（幂等 + `--check`）+ marker 校验 | ✅ |
| 13 | Install device tree | `build-core.sh`：rsync（0 差异时跳过）+ 条件 `chmod +x` | ✅ 增强 |
| 14 | Clone common tree | PD2415 无 common tree | ➖ |
| 15 | Apply device tree patches (`apply-patches.sh`) | 条件调用；本设备树无该脚本（空操作） | ✅ |
| 16 | Validate boot image offsets | `check-boot-offsets.sh`，编译前执行 | ✅ |
| 17 | Sync Device Dependencies | 有条件：仅当存在 `omni/twrp.dependencies` 才 `convert.sh` + `repo sync` | 🔶 无该文件时跳过（无条件 `repo sync` 会破坏增量） |
| 18 | Drop sync metadata (`rm -rf .repo`) | 本地**保留** `.repo` 与 `/fox/.pinned-manifest` | 🔶 增量构建必需 |
| 19 | Check compilation capacity | 不适用 | ➖ |
| 20 | Building OrangeFox（env + lunch + printconfig + make） | 环境变量逐项一致，含 `OF_BUILD_JOBS` / `NINJA_ARGS` / `SOONG_UI_NINJA_ARGS`；`set +u` 后 `source envsetup.sh` + `lunch twrp_PD2415-ap2a-eng` + `printconfig` + `fox_env.sh` 兜底 | ✅ 另加快速路径（见下） |
| 21 | Verify recovery payload | recovery root / 清单存在性 + `mkbootfs` 警告；本设备树无 `prebuilt/recovery_modules`，essential 逐名比对不适用 | ✅ |
| 22 | Package vendor_boot（A/B/C 三路线） | 路线 A（`package-vendor-boot.sh`，条件）→ 路线 B（平台片段重组 + AVB，PD2415 实际走这条）→ 路线 C（AOSP 产物 + 结构校验） | ✅ |
| 23 | Report compiler cache | 构建结束 `ccache -s` | ✅ |
| 24 | Collect release artifact | 过滤空壳 zip + 收集 OrangeFox img/zip + `recovery.img`（存在时）+ 最终镜像 + `sha256sums.txt` | ✅ |
| 25 | Save compiler cache | `ofox-ccache` 卷持久 | ✅ |
| 26 | Upload release artifact | 宿主 `/Users/longmo/twrp/artifacts/` | ➖ |
| 27 | Upload build diagnostics | `artifacts/orangefox-build.log` | ➖ |
| 28 | Diagnose build failure（5 段） | `build-core.sh diagnose_failure()`：目标结果 / FAILED 段 / 错误关键字 / 产物大小 / BoardConfig | ✅ |
| 29 | Clean build worktree | 本地保留，供增量使用 | 🔶 |
| 30 | release job（`PUBLISH=true`，创建 prerelease） | 未实现 | ❌ 按约定「CI 保留做发版」 |

## 编译时修补（patches）核对

| 补丁 | CI | 本地 | 状态 |
|---|---|---|---|
| `orangefox-build-make.patch` → `build/make` | ✅ | ✅ 幂等应用 + marker `BUILD_BROKEN_PLUGIN_VALIDATION` / `Fox_Before_Recovery_Image` 校验 | ✅ |
| `orangefox-vendor-twrp.patch` → `vendor/twrp` | ✅ | ✅ 幂等应用 + `orangefox_soong.mk` 校验 | ✅ |
| `orangefox-recovery.patch` | 刻意不应用（含 rodin 硬件专属改动） | 同样不应用 | ✅ 一致 |
| 设备树 `apply-patches.sh` | 条件执行 | 条件执行（本树无） | ✅ |

## 本地额外的增强（CI 没有，但不改变产物语义）

1. **LFS 实体化**：CI 用 `git lfs pull`；本地直接走 LFS media endpoint，带断点续传、缓存与 sha256 硬校验，且**不写旧仓库**。
2. **快速增量路径**：设备树无变化时 `ninja -f out/combined-<product>.ninja <target> -j8`，跳过 soong 全量 Android.bp 分析（CI 每次都是冷构建，无此问题）。实测增量 **320 s**。
3. **设备树零抖动安装**：dry-run 比对 + 条件 chmod + 排除 `.device-tree-commit`，避免 soong glob 失效。
4. **内存预算**：容器 20 GiB（AOSP 14 的 `soong_ui` 用 `env -i` 启动 `soong_build`，无法用 `GOMEMLIMIT` 约束）。
5. **`-j8`**：CI 按 runner 的 4 vCPU 用 `-j4`，本机 8 核。

## 结论

- CI 主 job 的 **30 个步骤**中，28 个已本地实现或由等价环境替代；2 个有意不做（#30 发版、#11 的 sync-script 兜底）。
- **全部编译时修补**（2 个 OrangeFox 补丁 + 设备树可选 `apply-patches.sh`）与 CI 完全一致。
- 产物语义一致：同样走路线 B、同样的 AVB salt/算法、同样的 134217728 字节分区、同样的空壳 zip 过滤。
