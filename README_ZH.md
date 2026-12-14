# OnePlus Ace 6 (`PLQ110` / `ktm`) — 定制内核自动构建器

[English](./README.md) | 简体中文

基于 `LineageOS/android_kernel_oneplus_sm8750`（自动追踪 `lineage-24.0` 最新提交，当前 `6.6.164-android15-8-g2d6daf0b0524`）自动编译适配 **OnePlus Ace 6（`PLQ110` / `OP6113L1` / `ktm`，骁龙 8 Elite `SM8750`）** 的规范 GKI 版本串定制内核，适用于运行 PixelOS 17 / LineageOS 24.0（Android 17）的设备。

> 完整的架构说明、踩坑记录、KABI 注意事项、追平 ROM 更新与跨机型移植手册请见 **[KERNEL_GUIDE.md](./KERNEL_GUIDE.md)**。

## 内置特性一览

| 类别 | 特性 | 说明 |
| :--- | :--- | :--- |
| **Root 与隐蔽** | **BakaSU (`main`) + 官方匹配管理器 APK** | 内核内置（Built-in），SUSFS Inline Hook，自带图形化 SuSFS 管理界面，默认关闭 `KSU_DEBUG` / `KPM`；CI 自动拉取对应分支官方签名的 `arm64-v8a` BakaSU 管理器 APK，经 APK v2 整包摘要与内核 `manager_sign.h` 证书双重验签后随 Release 一同发布 |
| **Root 与隐蔽** | **SuSFS (`gki-android15-6.6`) + 隐蔽加固** | 完整启用 `sus_path` / `sus_mount` / `sus_map` / `sus_kstat` / `spoof_uname` / `hide_ksu_susfs_symbols` / `spoof_cmdline_or_bootconfig` / `open_redirect`，叠加 **Unicode 绕过修复**、**隐藏 ADB/JDWP 调试套接字**与 **`/proc/config.gz` 敏感项擦除** |
| **无挂载重定向** | **NoMount (`dev`) + 同版本配套元模块** | 内核 VFS 层路径重定向，减少或消除传统 OverlayFS / Magic Mount 产生的 `Mount Gap`；CI 自动用同一 commit 编译配套 `NoMount-*-arm64.zip` 元模块并随内核 Release 一同发布 |
| **分区防砖保护** | **Baseband Guard (BBG)** | 基于 Linux Security Module (LSM)，拦截对 `modem` / `baseband` / `persist` / `efs` 等关键分区的未授权写入 |
| **PC 游戏模拟** | **NTSync** | Linux 6.14 `/dev/ntsync` 反向移植，给 Winlator / Wine / Box64 提供内核级同步加速 |
| **原生 Linux 容器** | **Droidspaces 支持** | 启用 `PID_NS` / `USER_NS` / `IPC_NS` / `SYSVIPC` / `POSIX_MQUEUE` / `DEVTMPFS` / `BINFMT_MISC` / `MACVLAN` / `IP_SET` 等，打入 **`SYSVIPC` KABI 保护补丁**与 **非 Root `USER_NS` 权限隔离补丁** |
| **抗 DPI 隧道** | **AmneziaWG（内置共存）** | 原生内核态 AmneziaWG（自动隔离符号与 slab/workqueue 名称），与系统自带 WireGuard 共存 |
| **调度器与编译链优化** | **BORE 5.9.6 + ADIOS + ThinLTO + AutoFDO + MLGO + Oryon + `zstd` 1.5.7** | KMI 安全版 **BORE 5.9.6**（EEVDF 突发交互优先，可通过 `/proc/sys/kernel/sched_bore` 热开关）、**ADIOS** 自适应块层 I/O 调度器（默认生效，可运行时热切回 `mq-deadline`）、Clang 20 **ThinLTO**（关闭 `TRIM_UNUSED_KSYMS` 保 KMI）+ **AutoFDO**（官方 `android/gki/aarch64/afdo/kernel.afdo` 跨文件热点内联）+ 链接期 **MLGO** 寄存器分配 + `-mtune=oryon-1`、`lib/zstd` 升级至 `v1.5.7`，以及 `RCU_LAZY` / `KFENCE_DEFERRABLE` / `WQ_POWER_EFFICIENT` / ARM64 AES-CE-CCM & SHA3 / `s2idle` / F2FS 调优 |
| **文件系统与网络** | **BBRv3 + FQ（默认） / NTFS3 / SquashFS / CAKE / FQ_PIE / kTLS / TTL** | KMI 安全版 Google **BBRv3** 与 `fq` 队列（编译默认 `bbr3` + `fq`，含 per-socket 上下文防 UAF 加固，与 `bbr`/`cubic` 共存）、原生 OTG 读写 NTFS、SquashFS（XZ/ZSTD）、CAKE & FQ_PIE 队列算法、TTL/HL 改写与内核态 kTLS（保留原内核 WireGuard / eBPF / TPROXY / USB HID） |
| **驱动与 KABI 门禁** | **上游动态 Defconfig + 规范 GKI `vermagic` + KABI CRC 校验** | 直接从上游 `gki_defconfig` + `vendor/sun_perf.config` + `vendor/oplus/sun_perf.config` 实时合成基线配置（4K 页、ThinLTO + `TRIM_UNUSED_KSYMS=n`、kCFI、BTF、`MODVERSIONS`），采用标准 Android 15 GKI KMI 版本命名（`6.6.164-android15-8-g<12位commit>`，无 `-4k`/`+`/`-dirty` 后缀），CI 自动比对 `vmlinux` 全量导出符号 CRC，确保 `/vendor_dlkm/*.ko` 兼容 |

## Release 版本说明
* **Full 满血版**（`v6.6.164-full-*`）：包含上述全部特性（BakaSU + 官方签名管理器 APK + SuSFS + 隐蔽加固 + NoMount + 同版本元模块 + BBG + NTSync + Droidspaces + AmneziaWG + zstd 1.5.7 + BBRv3 + FQ + ADIOS + BORE 5.9.6 + ThinLTO/AutoFDO/MLGO/Oryon/休眠/F2FS 调优 + NTFS3/SquashFS/CAKE/FQ_PIE/TTL/kTLS）。
* **Pure 纯净版**（`v6.6.144-20261212-0308`）：仅包含 BakaSU + SuSFS，适合作为最简基线或对照兜底。
* 你也可以随时在 GitHub Actions 页面点击 **Run workflow** 按需自由开关每一项特性（或手动指定 `kernel_commit`）重新编译；工作流同时每周定时巡检上游 `LineageOS/android_kernel_oneplus_sm8750`（`lineage-24.0`）与各上游组件（仅检测内核相关路径变更），有实质更新时自动合并并编译发布新版 `Full` Release。

## 刷入前必读（安全流程）
1. **先备份**：刷入前务必备份当前槽位的 `boot_a/b` 和 `init_boot_a/b`。
2. **还原 `init_boot` 并安装配套管理器**：如果当前是通过修补 `init_boot` 挂载原版 KernelSU LKM，刷入内置 BakaSU 内核后请把 `init_boot` 恢复为原版未修补镜像，并直接安装同一个 Release 附带的官方签名 `BakaSU_*-arm64-v8a-release.apk`（支持直接覆盖升级，管理器已内置 SuSFS 图形配置界面，无需再装第三方 `susfs4ksu` 用户态模块）。
3. **刷入方式**：
   * 推荐在系统内使用 **ReKernelFlasher**（或 HorizonKernelFlasher）先备份原 `boot`，再直接刷入 `AnyKernel3-*.zip`（刷机包已内置 64 位 `arm64-tools` 并锁定 `BLOCK=boot;`，仅替换 `boot` 中的 `Image`，自动保留原 `dtb` 与 boot header v4）；
   * 或将原 `boot.img` 解包替换 `Image` 重打包后，在电脑上先用 `fastboot boot new_boot.img` 临时启动测试 Wi-Fi、信号、指纹、触控正常再正式刷入。
4. **配套安装 NoMount 元模块**：刷入新内核重启后，在 BakaSU 管理器中直接刷入同一个 Release 附带的 `NoMount-*-arm64.zip`，确保用户态 `nm` CLI / WebUI 与内核内置 NoMount 驱动处于完全一致的 commit。

## LineageOS / Project Infinity X 推荐 SuSFS 隐藏路径
进入 BakaSU 管理器内置的 **SuSFS** 页面，可在 **Path (`sus_path`)** / **Map (`sus_map`)** 中按需添加：
* `/system/addon.d`
* `/system/framework/org.lineageos.platform-res.apk`
* `/system/framework/org.lineageos.platform.jar`
* `/system_ext/overlay/LineageFrameworksOverlay.apk`
* `/vendor/overlay/org.infinity.platform-res__infinity_ktm__auto_generated_rro_vendor.apk`
* `/product/overlay/framework-res__infinity_ktm__auto_generated_rro_product.apk`
