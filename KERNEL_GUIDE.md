# OnePlus Ace 6 (`ktm`) 定制内核工程文档与迁移交接手册

本文档记录 `meanlint/oneplus-ace6-ktm-bakasu-kernel` 项目的完整技术架构、已验证的实机状态、所有踩坑细节、日常维护流程，以及在另一台设备或移植到其他机型/ROM 时如何快速继续开发。

---

## 1. 项目现状总览

* **GitHub 仓库**：`https://github.com/meanlint/oneplus-ace6-ktm-bakasu-kernel`
* **目标设备**：OnePlus Ace 6（型号 `PLQ110` / `OP6113L1`，代号 `ktm`，平台 `sun` / 骁龙 8 Elite `SM8750`）
* **目标系统基准**：PixelOS 17 / LineageOS 24.0（Android 17，4K 页大小，A/B 分区，boot header v4）
* **上游内核源码**：
  * 主内核：`https://github.com/LineageOS/android_kernel_oneplus_sm8750`
  * 分支与基线配置：自动追踪 `lineage-24.0` 最新提交（如 `2d6daf0b052473a3967e57b2ac3de170656fefe9`，`6.6.164-android15-8-g2d6daf0b0524`），构建期直接由上游 `gki_defconfig` + `vendor/sun_perf.config` + `vendor/oplus/sun_perf.config` 实时合成基线 `.config`（与 `LineageOS/android_device_oneplus_sm8750-common` 的 `BoardConfigCommon.mk` 完全一致）
  * 配套模块树：`https://github.com/LineageOS/android_kernel_oneplus_sm8750-modules`（`lineage-24.0`，供内核构建期解析 OPLUS 软链接）
* **已实机验证通过的 Release**：
  * **Pure 版**（`v6.6.144-20261212-0308`）：仅 `BakaSU + SuSFS`
  * **Full 满血版**（`v6.6.144-full-20261212-0404`）：`BakaSU + SuSFS + NoMount + BBG + NTSync + Droidspaces + NTFS3/SquashFS/CAKE`
    * 实机开机 `dmesg` 验证：`baseband_guard` LSM 初始化成功、`NoMount: Loaded successfully`、`BakaSU Built-in (35308, uapi: 6)` 运行正常、`SuSFS v2.4.0 (GKI)` 生效、`CONFIG_NTSYNC=y` 生效、现有 `/vendor_dlkm` 全部驱动加载正常。

---

## 2. 仓库目录结构与职责

```text
.
├── .github/workflows/build.yml        # GitHub Actions 自动化编译、校验、AnyKernel3 打包与 Release 发布
├── anykernel/anykernel.sh             # AnyKernel3 刷机脚本（仅替换 boot 内 Image，保留原 dtb 与 header v4）
├── scripts/apply_susfs.sh             # 按 KABI 兼容顺序打补丁、检查 .rej、由上游 defconfig 片段合成并应用 Kconfig
├── scripts/integrate_amneziawg.sh     # 将 AmneziaWG 符号/slab 隔离后内置集成（与 WireGuard 共存）
├── scripts/build_nomount_module.sh    # 用内核同 commit 的 NoMount 源码通过 zig cc 编译配套 arm64 元模块 ZIP
├── scripts/fetch_bakasu_manager.sh    # 拉取对应分支官方签名的 arm64 BakaSU 管理器 APK 并按 manager_sign.h 做完整 v2 密码学验签
├── scripts/check_kabi.sh              # 提取 vmlinux 导出符号 CRC 并与上次 Release 基线自动比对门禁
├── scripts/check_upstream.sh          # 巡检 LineageOS sm8750 与各上游组件最新 commit 并比对上次 Release 状态
├── README.md                          # 面向用户的英文默认说明与刷机指南
├── README_ZH.md                       # 面向用户的中文说明与刷机指南
└── KERNEL_GUIDE.md                    # 本工程交接文档
```

---

## 3. 核心集成顺序与依赖来源（不可随意调换）

`scripts/apply_susfs.sh` 严格按 `WildKernels` 生产验证过的顺序集成，避免补丁互相冲突或破坏 KABI：

1. **BakaSU**（`https://github.com/Baka-SU/BakaSU`，默认 `main` 分支）
   * 方式：官方 `kernel/setup.sh` 建立 `drivers/kernelsu` 软链接并修改 `drivers/Makefile`、`drivers/Kconfig`；打包阶段由 `scripts/fetch_bakasu_manager.sh` 自动拉取对应 `BAKASU_REF` 分支最新官方 CI（或回退到官方 Release）签名的 `arm64-v8a` 管理器 APK，执行完整的 APK Signature Scheme v2 密码学验签（比对 `KernelSU/kernel/manager/manager_sign.h` 中的 `EXPECTED_SIZE_BAKASU`/`EXPECTED_HASH_BAKASU`）后随 Release 一同发布，保持原厂签名可直接覆盖升级。
   * Hook 模式：`CONFIG_KSU=y`（Built-in）+ `CONFIG_KSU_SUSFS=y`（SUSFS Inline Hook），关闭 `KSU_TRACEPOINT_HOOK` / `KSU_MANUAL_HOOK` / `KSU_DEBUG` / `KSU_TOOLKIT_SUPPORT`。
2. **SuSFS**（`https://gitlab.com/simonpunk/susfs4ksu.git`，分支 `gki-android15-6.6`）
   * 拷贝 `kernel_patches/fs/*` 和 `kernel_patches/include/linux/*`；
   * 打 `kernel_patches/50_add_susfs_in_gki-android15-6.6.patch`；
   * 开启全部隐藏项：`SUS_PATH`、`SUS_MOUNT`、`SUS_KSTAT`、`SPOOF_UNAME`、`ENABLE_LOG`、`HIDE_KSU_SUSFS_SYMBOLS`、`SPOOF_CMDLINE_OR_BOOTCONFIG`、`OPEN_REDIRECT`、`SUS_MAP`、`PRIORITY_UID_FILTER`。
3. **隐蔽与安全加固**（`WildKernels/kernel_patches`）：
   * `common/unicode_bypass_fix_6.1+.patch`（修复零宽 Unicode 路径归一化绕过）；
   * `common/hide_adb_jdwp_sockets.patch`（对 App UID 隐藏 `/dev/socket/adbd` 与 `@jdwp-control`，不影响无线/USB 调试）；
   * `common/fake_config.patch`（构建期通过 `CONFIG_FAKE_DISABLE` 擦除 `/proc/config.gz` 中的 `KSU`/`SuSFS`/`NoMount`/`BBG`/`AmneziaWG`/`IP6_NF_NAT` 等定制痕迹，同时保留真实的 `kernel.config` 发布到 Release）。
4. **Baseband Guard (BBG)**（`https://github.com/vc-teahouse/Baseband-guard`）
   * 方式：官方 `setup.sh`；
   * **必须同时修改两处**：`security/Kconfig` 的 `config LSM` 默认值，以及 `out/.config` 中的 `CONFIG_LSM`（在 `selinux` 后追加 `,baseband_guard`），再启用 `CONFIG_BBG=y`。
5. **Droidspaces / Linux 原生容器**（`https://github.com/ravindu644/Droidspaces-OSS`）
   * 先打 **`001.GKI-below-6.12-fix_sysvipc_kabi_6_7_8.patch`**（用 Android 预留 ABI padding 吸收 `SYSVIPC` 结构体成员，保住 `/vendor_dlkm` 导出符号 CRC）；
   * 再打 **`0001-Guard-USER_NS-for-non-root-users.patch`**（限制非 Root 普通 App 创建 `USER_NS`，消除未特权用户命名空间提权面）；
   * 仅启用 KABI 安全的容器选项：`PID_NS`、`USER_NS`、`SYSVIPC`、`POSIX_MQUEUE`、`IPC_NS`、`DEVTMPFS`、`BINFMT_MISC`、`MACVLAN`、`IP6_NF_NAT`、`IP_SET` 等。
6. **NTSync 反向移植**（`https://github.com/WildKernels/kernel_patches`）
   * 按序打 `common/ntsync/ntsync_compat_android15-6.6.patch` 与 `common/ntsync/ntsync_base.patch`，开启 `CONFIG_NTSYNC=y`。
7. **NoMount**（`https://github.com/maxsteeel/nomount`，`dev` 分支）
   * 方式：巡检阶段锁定 `dev` 最新 commit，通过官方 `kernel/setup.sh <commit>` 建立 `fs/nomount` 软链接并注入 VFS 钩子，开启 `CONFIG_NOMOUNT=y`；打包阶段由 `scripts/build_nomount_module.sh` 从同一个 `sm8750/NoMount` 检出用 Zig (`zig cc`) 静态编译 `nm-arm64` / `lkmloader-arm64` 并产出配套 `NoMount-*-arm64.zip` 随 Release 一同发布。
8. **经审计的 Oryon / 功耗 / F2FS / 硬件加密微优化**（`WildKernels/kernel_patches` + Kconfig + Clang 20）：
   * 补丁：`avoid_extra_s2idle_wake_attempts.patch`、`minimise_wakeup_time.patch`、`reduce_freeze_timeout.patch`、`clear_page_16bytes_align.patch`、`f2fs_reduce_congestion.patch`、`f2fs_enlarge_min_fsync_blocks.patch`、`reduce_gc_thread_sleep_time.patch`；
   * Kconfig：`KFENCE_DEFERRABLE`、`RCU_NOCB_CPU_DEFAULT_ALL` + `RCU_LAZY`（关闭 `RCU_LAZY_DEFAULT_OFF`）、`WQ_POWER_EFFICIENT_DEFAULT`、`CRYPTO_AES_ARM64_CE_CCM`、`CRYPTO_SHA3_ARM64`；
   * 编译调优：**Clang ThinLTO**（`CONFIG_LTO_CLANG_THIN=y` + 强制 `CONFIG_TRIM_UNUSED_KSYMS=n` 保 KMI）+ **Clang AutoFDO**（`CONFIG_AUTOFDO_CLANG=y` + 内核自带 `android/gki/aarch64/afdo/kernel.afdo`，经 ThinLTO 链接期 `--lto-sample-profile=` 解锁跨文件热点内联，并自动在 `arch/arm64/kvm/hyp/nvhe/Makefile.nvhe` 补齐 `AUTOFDO_PROFILE := n` 以兼容 Clang ≥ 20 的 `gen-hyprel`）+ **MLGO** 机器学习寄存器分配（ThinLTO 下通过 `ld.lld` 包装器在链接期注入 `-mllvm=-regalloc-enable-advisor=release`，非 LTO 下自动回退编译期 `KCFLAGS`）+ `-mtune=oryon-1`；带独立 `enable_thinlto` / `enable_autofdo` 开关可随时回退。
   * 已审计排除：破坏 `tcp_sock` KABI 的 `CONFIG_MPTCP`、缺少配套用户态策略的 `HMBIRD`/`sched_ext`、反向移植面过大的 `mTHP` / `ZRAM compressed_writeback`、无用户态会暴露 `/dev/vpnhide_ctrl` 的 `VPNHide`，以及含非法内核 NEON 的 `optimise_memcmp.patch`、`int_sqrt.patch`、`file_struct_8bytes_align.patch`、`add_timeout_wakelocks_globally.patch`。
9. **AmneziaWG 原生内置**（`https://github.com/amnezia-vpn/amneziawg-linux-kernel-module`）：
   * 由 `scripts/integrate_amneziawg.sh` 将内部 `wg_*` 符号、`allowedips_node`/`ratelimiter_entry` slab 名与 workqueue 名隔离为 `awg_*`，与 `CONFIG_WIREGUARD=y` 共存不冲突，开启 `CONFIG_AMNEZIAWG=y`。
10. **`lib/zstd` 1.5.7 升级**（`https://github.com/facebook/zstd` `v1.5.7`）：
    * 通过官方 `contrib/linux-kernel` importer (`make import`) 将内核 `lib/zstd` 从 1.5.2 升级到 1.5.7（本机 `CRYPTO_ZSTD`/`F2FS_FS_ZSTD`/`SQUASHFS_ZSTD` 全内置）。
11. **KMI 安全版 Google BBRv3 + FQ（默认 `bbr3` + `fq`）**（`Bouteillepleine/kernel_patches/common/bbrv3`）：
    * 打入 `0001-net-tcp-backport-BBRv3-to-android15-6.6.patch` 与 `0003-net-tcp-bbr3-own-the-private-ctx-per-socket-5.10-6.6.patch`（`tcp_sock` 仅复用 `unused:5` 中的 3 bit、`tcp_skb_cb` 复用原 16B 时间戳 union、`struct bbr3 *` 置于 `icsk_ca_priv[0]` 并绑定 `owner` 杜绝 `sk_clone_lock` 双重释放），开启 `CONFIG_TCP_CONG_BBR3=y` + `CONFIG_DEFAULT_BBR3=y` 以及 `CONFIG_NET_SCH_DEFAULT=y` + `CONFIG_DEFAULT_FQ=y`（`CONFIG_DEFAULT_NET_SCH="fq"`），双清重装 ROM 刷核后开箱即用。
12. **ADIOS 自适应块层 I/O 调度器**（`Bouteillepleine/kernel_patches/experimental/adios_ioscheduler_6.6.patch`）：
    * 零头文件/零 KABI 改动，开启 `CONFIG_MQ_IOSCHED_ADIOS=y` + `CONFIG_MQ_IOSCHED_DEFAULT_ADIOS=y`（运行时可通过 `/sys/block/<dev>/queue/scheduler` 随时切换）。
13. **KMI 安全版 BORE 5.9.6 CPU 调度器（EEVDF）**（`Bouteillepleine/kernel_patches/experimental/bore_6.6.patch`）：
    * 利用 `struct sched_entity` 空闲的 `ANDROID_KABI_USE(1, struct sched_burst *bore)` 保持字节布局不变，并在 `apply_susfs.sh` 中补齐 `set_protect_slice`、`dequeue_task_fair`、`sched_bore_init()` 三个锚点插入与花括号层级强断言；运行时可通过 `/proc/sys/kernel/sched_bore`（`0`/`1`）热开关。
14. **零 KABI 影响的附加文件系统/网络协议与队列**：
    * `CONFIG_NTFS3_FS=y`、`CONFIG_NTFS3_LZX_XPRESS=y`、`CONFIG_SQUASHFS=y`（含 `XZ`/`ZSTD`）、`CONFIG_NET_SCH_CAKE=y`、`CONFIG_NET_SCH_FQ_PIE=y`、`CONFIG_IP_NF_TARGET_TTL=y`、`CONFIG_IP6_NF_TARGET_HL=y`、`CONFIG_TLS=y`（kTLS）。

---

## 4. 关键踩坑记录与 KABI 红线（继续开发必读）

### 4.1 为什么必须同级克隆 `sm8750-modules`？
`LineageOS/android_kernel_oneplus_sm8750` 的 `drivers/base/` 下存在指向 `../../../sm8750-modules/oplus/kernel/touchpanel/...` 的软链接（如 `kernelFwUpdate`、`touchpanel_notify`、`magtransfer`）。
* 因此主内核目录名必须是 `sm8750/`，且同级必须存在 `sm8750-modules/`，否则 `make olddefconfig` 直接报 `can't open file "drivers/base/kernelFwUpdate/Kconfig"`。

### 4.2 怎么彻底规范 GKI `vermagic` 并消除 `-4k` / `+` / `-dirty`？
本机 `/vendor_dlkm/lib/modules/*.ko` 开启了 `CONFIG_MODVERSIONS=y`，要求内核 `uname -r` 与配套模块严格一致，且为符合 Android 15 `libkver` GKI 规范（`<w>.<x>.<y>-android15-8-g<12位commit>`）避免非标准 `-4k` 后缀特征，**必须同时满足 4 个条件**：
1. `CONFIG_LOCALVERSION_AUTO` 设为 disabled；
2. `CONFIG_LOCALVERSION="-android15-8-g<12位commit>"`（`apply_susfs.sh` 在 `LOCALVERSION_STR` 为空或 `auto` 时按 `git rev-parse --short=12 HEAD` 自动生成；如需适配旧 ROM 也可通过 `inputs.localversion` 手动覆盖）；
3. 打完补丁后 `git add -A && git commit`（保证工作区干净，不出现 `-dirty`）；
4. 执行 `make` 前显式 **`export LOCALVERSION=""`**（空字符串但已定义，即可禁止 `scripts/setlocalversion` 追加 `+`）。
5. 顺手设 `KBUILD_BUILD_USER=build-user`、`KBUILD_BUILD_HOST=build-host`、`KBUILD_BUILD_VERSION=1` 让 banner 与原版一致。

### 4.3 哪些内核选项绝对不能乱开？（会破坏 KABI）
* **`CONFIG_SYSVIPC=y` 绝不能在没打 Droidspaces KABI 补丁时单独开启**（会改 `task_struct` 导致 6000+ 导出符号 CRC 变化，所有 `/vendor_dlkm` 模块拒绝加载）。
* **不要开 `CONFIG_BRIDGE_NETFILTER=y`**（会改动 `struct sk_buff` 布局，容易让高通 Wi-Fi/网络驱动模块 CRC 校验失败）。
* **不要随意大改调度器**（如强行移植 `sched_ext` / HMBIRD 到非配套树）或把 `CONFIG_ARM64_4K_PAGES` 改成 16K 页。
* **建议保持 `CONFIG_WERROR` 关闭**：原内核用 AOSP Clang 22.0.2（`r596125`），Actions 使用公开可直连下载的 AOSP Clang 20.0.0（`r547379`），关闭 `WERROR` 可避免跨 Clang 版本的非致命告警中断编译。

### 4.4 BakaSU `main` vs `dev` UAPI 版本对应关系
* `BakaSU` **`main` 分支** → `ksu_uapi_version = 6` → 必须搭配 `main` / Release 管理器 APK（如 `ReSukiSU_v4.2.0-rc3_...`）；
* `BakaSU` **`dev` 分支** → `ksu_uapi_version = 7` → 如果装了 `com.resukisu.resukisu.dev` 管理器却刷了 `main` 内核，会弹窗“需要更新内核”。
* 若后续想切到 `dev` 内核：触发 Actions 时将 `bakasu_ref` 设为 `dev` 即可（`scripts/apply_susfs.sh` 已按 `${BAKASU_REF}` 动态拉取对应分支的 `kernel/setup.sh`）。

### 4.5 SuSFS 实机配置经验
* `sus_path` **必须使用 `--loop`（`add_sus_path_loop`）**，否则 Linux 回收 inode 缓存后标记会丢失，被隐藏路径会重新暴露；
* 本机为 `GKI` 变体，`cmdline_or_bootconfig` 伪装目标为 `/proc/bootconfig`（原系统含 `androidboot.verifiedbootstate = "orange"`，需改为 `"green"` 并通过文件路径持久化）。

### 4.6 ZRAM 现状说明
* 本机 `CONFIG_ZRAM=m`、`CONFIG_ZSMALLOC=m`，实际模块位于 `/system_dlkm/lib/modules/zram.ko`（已支持 `lzo / lzo-rle / lz4 / zstd` 且开启 `ZRAM_MULTI_COMP=y`、`ZRAM_WRITEBACK=y`）。
* 因为 `zram` 是 `.ko` 模块而非内置在 `Image`，若未来要加 `lz4k` / `lz4kd`，需要改为 `CONFIG_ZRAM=y`（并妥善处理开机加载旧 `zram.ko`）或同时构建并替换 `/system_dlkm/lib/modules/zram.ko`。

### 4.7 为什么 AnyKernel3 必须替换 `arm64-tools` 且锁定 `BLOCK=boot;`？
* **64 位工具**：骁龙 8 Elite（`SM8750` / Oryon）是**纯 64 位架构**，不支持运行 32 位 ARMv7 二进制；`osm0sis/AnyKernel3` 默认 `master` 分支自带的 `tools/busybox` 与 `tools/magiskboot` 是 32 位 ARM，在 ReKernelFlasher 等机内刷核工具中会直接报缺少 64 位工具无法刷入。因此 `build.yml` 打包时必须额外拉取 `osm0sis/AnyKernel3` 的 `arm64-tools` 分支覆盖 `AnyKernel3/tools/`，并用 `file` 强制校验 `busybox` 与 `magiskboot` 为 `ARM aarch64`。
* **GKI 2.0 必须写 `BLOCK=boot;`**：GKI 2.0 设备将 ramdisk 拆到了 8 MB 的 `init_boot` 分区，内核在 96 MB 的 `boot` 分区；`anykernel.sh` 若写 `BLOCK=auto;`，`ak3-core.sh` 会优先匹配到 `init_boot_a/b` 并触发 `New image larger than target partition` 中止刷入。固定为 `BLOCK=boot;` + `IS_SLOT_DEVICE=1;` + `split_boot; flash_boot;` 即可精准只刷入当前槽位的 `boot` 分区。

---

## 5. 在另一台设备上继续开发的快速上手指南

### 5.1 拉取仓库与命令行触发编译
```bash
git clone https://github.com/meanlint/oneplus-ace6-ktm-bakasu-kernel.git
cd oneplus-ace6-ktm-bakasu-kernel

# 登录 GitHub CLI（如未登录）
gh auth login

# 1) 触发默认满血版编译
gh workflow run build.yml

# 2) 触发纯净版编译（仅 BakaSU + SuSFS）
gh workflow run build.yml \
  -f enable_bbg=false \
  -f enable_nomount=false \
  -f enable_ntsync=false \
  -f enable_droidspaces=false \
  -f enable_extra_fs=false

# 3) 查看进度与日志
gh run list --limit 5
gh run view <RUN_ID> --log-failed
```

### 5.2 当 ROM / 上游内核升级新版本时如何同步？
已完全自动化，无需再从手机手动导出 `/proc/config.gz`：
1. **自动同步**：每周定时巡检会自动解析 `LineageOS/android_kernel_oneplus_sm8750`（`lineage-24.0`）最新 HEAD；若上游内核或任一组件有新提交，工作流会自动拉取最新源码、按上游 `gki_defconfig + vendor/sun_perf.config + vendor/oplus/sun_perf.config` 实时合成基线 `.config`，并按新提交生成规范 GKI 版本串 `-android15-8-g<12位commit>`（主版本号如 `6.6.164` 自动从 `sm8750/Makefile` 读取）后自动发布新版 Release；
2. **手动即时追平或锁定旧提交**：在 GitHub Actions 触发 `build.yml` 时，`kernel_commit` 留空即构建 `lineage-24.0` 最新提交；若要回退或锁定特定提交，填入 40 位 SHA 即可（如需匹配旧 ROM 的 `-4k-g...` 也可通过 `localversion` 手动覆盖）；
3. **如某次新 ROM 新增了额外上游片段**：只需调整 `scripts/apply_susfs.sh` 中的 `UPSTREAM_DEFCONFIGS` 变量（或传入显式 defconfig 文件路径回退）。

### 5.3 移植到其他机型或新 ROM（如自建 YAAP）的改动清单
如果想把这套自动化流水线复用到另一台设备或自建 YAAP ROM，只需要改 **4 个地方**：
1. **`scripts/apply_susfs.sh` 的 `UPSTREAM_DEFCONFIGS`**：改为目标设备在 `BoardConfig*.mk` 中对应的 `TARGET_KERNEL_CONFIG` 片段组合（或传入目标设备的 `/proc/config.gz` 静态文件路径）；
2. **`.github/workflows/build.yml`**：
   * 替换内核仓库 URL、分支/commit（如无 OPLUS 软链接可去掉 `sm8750-modules` 克隆）；
   * 修改 `EXPECTED_VER` 的主版本号（如 `6.1.xx` / `6.6.xx` / `6.12.xx`）及对应的 `susfs_branch`（如 `gki-android14-6.1` / `gki-android15-6.6` / `gki-android16-6.12`）；
   * 按目标内核版本调整 `scripts/apply_susfs.sh` 中的 `ntsync` 与 `Droidspaces` 补丁路径。
3. **`anykernel/anykernel.sh`**：更新 `device.name*` 与目标设备的 `boot` 分区策略（A/B 槽位、header 版本、是否包含 DTB）。
4. **验证**：先在目标设备上备份原 `boot` / `init_boot`，用 `fastboot boot` 临时启动测试全部外设驱动正常再正式刷入。

### 5.4 自动定期巡检与上游同步机制
`.github/workflows/build.yml` 已配置每周一次的定时巡检（`cron: "0 20 * * 0"`，即北京时间每周一 04:00），通过 `scripts/check_upstream.sh` 实现“有实质更新才编译发版”：
* **精准路径过滤**：追踪 `LineageOS/android_kernel_oneplus_sm8750`（`lineage-24.0` HEAD）以及真正影响内核镜像、配套元模块与官方管理器的上游组件路径——`BakaSU`（`kernel/` + 官方 `build-manager` 产物）、`SuSFS`（`gki-android15-6.6`）、`NoMount`（`kernel/`、`userspace/`、`module/`）、`Baseband Guard`、`AmneziaWG`（`src/`）、`Droidspaces-OSS`（SYSVIPC KABI 补丁单文件）、`WildKernels/kernel_patches`（`common/ntsync` + 11 个单文件补丁）以及 `Bouteillepleine/kernel_patches`（BBRv3 双补丁 + ADIOS 6.6 + BORE 6.6，均按 Git Blob SHA 精确比对），避免因 README 或无关机型补丁触发无意义重编；
* **零仓库污染的状态记录**：每次默认 `Full` 构建发布的 Release 会附带一个 `upstream-state.env` 资产文件；定时任务启动时拉取最近一次包含该文件的 Release 进行 SHA 比对，全无变化则直接跳过编译，有变化（包括上游内核新提交）则自动拉取最新上游源码、实时合成上游 defconfig 并编译发布新 Release，在 Release Notes 附上各组件 diff 链接；
* **KABI 自动门禁（`scripts/check_kabi.sh`）**：每次编译结束后提取 `vmlinux` 全部导出符号 CRC 并打包为 `kabi-crcs.txt.gz` 随 `Full` Release 归档；后续构建会自动与上次基线逐一比对，只要有任意符号 CRC 变化或被删除即直接阻断构建（除非显式设置 `allow_kabi_drift=true` 或切换了新的 `kernel_commit`）。
* **CI 加速与现代化**：工作流已接入 `ccache`（`CC="ccache clang"` + `actions/cache@v6` 持久化），并将所有 GitHub Actions 升级至 Node 24 原生大版本（`checkout@v7`、`cache@v6`、`upload-artifact@v7`、`action-gh-release@v3`）。
* **自动防 60 天休眠保活**：定时巡检时顺带检查最近一次提交时间，仅当仓库连续 **>= 45 天无任何提交**时才自动推送一条空提交（`git commit --allow-empty`）重置 GitHub 的 60 天定时任务暂停计时器，平时零干扰、不产生多余文件。
* 如需调整频率（如改为半月一次 `0 20 1,15 * *`），直接修改 `.github/workflows/build.yml` 的 `schedule.cron` 即可。

---

## 6. 后续可扩展方向（Roadmap）
1. ~~**自动打包同 Commit 配套的 `NoMount` 元模块 ZIP**~~（已完成）：在 `build.yml` 中引入缓存的官方 Zig (`0.17.1`) 工具链与 `scripts/build_nomount_module.sh`，将内核集成的同一个 `maxsteeel/nomount` commit 编译成配套 `NoMount-*-arm64.zip` 直接随内核一起上传到 Release，彻底杜绝内核与元模块版本错位。
2. ~~**支持 BakaSU `dev`（`uapi = 7`）无缝切换**~~（已完成）：`scripts/apply_susfs.sh` 已按 `BAKASU_REF` 动态拉取对应分支的 `setup.sh`。
3. ~~**动态读取 `KERNELVERSION`**~~（已完成）：`build.yml` 已自动从 `sm8750/Makefile` 读取 `VERSION.PATCHLEVEL.SUBLEVEL`。
4. **实验性分支**：测试 `lz4kd` 或集成到自建 YAAP（纯 AOSP 无 LineageOS 痕迹）ROM；已审计排除不支持 6.6 且破坏 `pglist_data` KABI 的 `kcompressd`、含非法内核 NEON 指令的 `optimise_memcmp.patch` 以及与无线 ADB 冲突的 `usbadb-gate`。
