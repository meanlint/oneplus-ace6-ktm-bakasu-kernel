# OnePlus Ace 6 (`PLQ110` / `ktm`) — BakaSU + SuSFS Kernel Builder

基于 `LineageOS/android_kernel_oneplus_sm8750`（`lineage-24.0`，精确锁定 commit `01ee97578159`）自动编译内置 **BakaSU + SuSFS** 的内核，适配运行 Project Infinity X / LineageOS 24.0（Android 17，`6.6.144-4k`）的一加 Ace 6。

## 核心配置亮点
* **精确保留 KMI / `vermagic`**：直接基于实机 `/proc/config.gz`（`4K` 页、无 LTO、CFI、BTF、`MODVERSIONS`），并锁定 `CONFIG_LOCALVERSION="-4k-g01ee97578159"`、关闭 `LOCALVERSION_AUTO`，直接兼容现有 `/vendor_dlkm/lib/modules/*.ko`。
* **BakaSU 内置 + SuSFS Inline Hook**：采用 `Baka-SU/BakaSU`（`main` 分支）+ `simonpunk/susfs4ksu`（`gki-android15-6.6`），完整启用 `sus_path`、`sus_mount`、`sus_map`、`sus_kstat`、`spoof_uname`、`hide_ksu_susfs_symbols`、`spoof_cmdline_or_bootconfig`、`open_redirect`；默认关闭 `KPM` 和 `KSU_DEBUG` 以最小化暴露面。
* **安全打包**：输出仅替换 `boot` 中内核 `Image` 的 AnyKernel3 刷机包（保留原 `dtb` 与 boot header v4）以及裸 `Image`。

## 刷入前必读（安全流程）
1. **先备份**：刷入前先备份当前能正常开机的 `boot_a/b` 和 `init_boot_a/b`。
2. **还原 `init_boot`**：如果当前是通过修补 `init_boot` 挂载原版 KernelSU LKM，刷入内置 BakaSU 内核后请把 `init_boot` 恢复为原版未修补镜像，并安装 **BakaSU 管理器** 与 **susfs4ksu 用户态模块**。
3. **刷入方式**：推荐用兼容的内核刷写工具（如 HorizonKernelFlasher / Kernel Flasher）刷入 `AnyKernel3-*.zip`，或用原 `boot.img` 解包替换 `Image` 后先 `fastboot boot new_boot.img` 临时启动测试 Wi-Fi、信号、指纹、触控正常再正式刷入。

## 针对 LineageOS / Project Infinity X 的推荐 SuSFS 隐藏路径
装好 `susfs4ksu` 用户态模块后，可尝试将以下路径加入 `sus_path` / `sus_map`：
* `/system/addon.d`
* `/system/framework/org.lineageos.platform-res.apk`
* `/system/framework/org.lineageos.platform.jar`
* `/system_ext/overlay/LineageFrameworksOverlay.apk`
* `/vendor/overlay/org.infinity.platform-res__infinity_ktm__auto_generated_rro_vendor.apk`
* `/product/overlay/framework-res__infinity_ktm__auto_generated_rro_product.apk`
