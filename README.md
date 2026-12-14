# OnePlus Ace 6 (`PLQ110` / `ktm`) — Custom Kernel Builder

English | [简体中文](./README_ZH.md)

Automated GitHub Actions kernel builder for **OnePlus Ace 6 (`PLQ110` / `OP6113L1` / `ktm`, Snapdragon 8 Elite `SM8750`)**, automatically tracking `LineageOS/android_kernel_oneplus_sm8750` (`lineage-24.0`, currently `6.6.164-android15-8-g2d6daf0b0524`). Built for devices running **PixelOS 17** / **LineageOS 24.0** (Android 17).

> For full engineering architecture, KABI guardrails, troubleshooting notes, ROM-sync procedures, and cross-device porting instructions, see **[KERNEL_GUIDE.md](./KERNEL_GUIDE.md)** (Chinese).

## Feature Highlights

| Category | Feature | Details |
| :--- | :--- | :--- |
| **Root & Stealth** | **BakaSU (`main`) + Official Manager APK** | Built-in (`CONFIG_KSU=y`) with SUSFS Inline Hook and built-in SuSFS GUI; `KSU_DEBUG` and `KPM` disabled by default; CI fetches the matching officially signed `arm64-v8a` BakaSU Manager APK, verifies its full APK Signature Scheme v2 digest & certificate against `manager_sign.h`, and attaches it to the Release |
| **Root & Stealth** | **SuSFS (`gki-android15-6.6`) + Stealth Hardening** | Full SuSFS suite (`sus_path` / `sus_mount` / `sus_map` / `sus_kstat` / `spoof_uname` / `hide_ksu_susfs_symbols` / `spoof_cmdline_or_bootconfig` / `open_redirect`) plus **Unicode bypass fix**, **hidden ADB/JDWP sockets** for app UIDs, and **scrubbed `/proc/config.gz`** |
| **Mountless VFS** | **NoMount (`dev`) + Matching Metamodule** | Kernel VFS path redirection to minimize or eliminate `Mount Gap` artifacts from OverlayFS / Magic Mount; CI compiles and attaches the exact same-commit `NoMount-*-arm64.zip` metamodule alongside the kernel Release |
| **Partition Guard** | **Baseband Guard (BBG)** | LSM-based protection blocking unauthorized writes to critical partitions (`modem` / `baseband` / `persist` / `efs`) |
| **PC Emulation** | **NTSync** | Backported Linux 6.14 `/dev/ntsync` primitive for Winlator / Wine / Box64 synchronization acceleration |
| **Linux Containers** | **Droidspaces Support** | Enables `PID_NS` / `USER_NS` / `IPC_NS` / `SYSVIPC` / `POSIX_MQUEUE` / `DEVTMPFS` / `BINFMT_MISC` / `MACVLAN` / `IP_SET`, paired with the **`SYSVIPC` KABI padding patch** and **non-root `USER_NS` guard** |
| **Obfuscated VPN** | **AmneziaWG (Built-in)** | Native in-tree AmneziaWG (`amneziawg` interface) with isolated symbols, slab caches, and workqueues so it coexists cleanly with stock built-in WireGuard (`wireguard`) |
| **Schedulers & Compiler** | **BORE 5.9.6 + ADIOS + ThinLTO + AutoFDO + MLGO + Oryon** | KMI-safe **BORE 5.9.6** CPU scheduler on EEVDF (`ANDROID_KABI_USE`, runtime toggle via `/proc/sys/kernel/sched_bore`), **ADIOS** adaptive deadline I/O scheduler as default blk-mq elevator (runtime switchable), Clang 20 **ThinLTO** (`TRIM_UNUSED_KSYMS=n`) + **AutoFDO** (`android/gki/aarch64/afdo/kernel.afdo`, full cross-file inlining) + link-time **MLGO** register allocation + `-mtune=oryon-1`, plus `lib/zstd` `v1.5.7`, `RCU_LAZY`, `KFENCE_DEFERRABLE`, `WQ_POWER_EFFICIENT_DEFAULT`, ARM64 AES-CE-CCM/SHA3, `s2idle`/alarmtimer/freezer, 16B `clear_page`, and F2FS tuning |
| **FS & Networking** | **BBRv3 + FQ (Default) / NTFS3 / SquashFS / CAKE / FQ_PIE / kTLS / TTL** | KMI-safe Google **BBRv3** with Fair Queue (`fq`) as compile-time default (`bbr3` + `fq`, hardened per-socket ctx ownership, coexists with `bbr`/`cubic`), native OTG NTFS read/write, SquashFS (XZ/ZSTD), CAKE & FQ_PIE qdisc, TTL/HL netfilter targets, and kTLS (retaining stock WireGuard, eBPF, TPROXY, and USB HID) |
| **KABI & CI Safety** | **Upstream Defconfig + Standard GKI `vermagic` + KABI CRC Gate** | Synthesizes base `.config` live from upstream `gki_defconfig` + `vendor/sun_perf.config` + `vendor/oplus/sun_perf.config` (4K pages, `LTO_CLANG_THIN` with `TRIM_UNUSED_KSYMS=n`, `CFI_CLANG`, BTF, `MODVERSIONS`), using standard Android 15 GKI KMI release naming (`6.6.164-android15-8-g<12hex>`, no custom `-4k`/`+`/`-dirty` suffix); CI automatically diffs all exported `vmlinux` symbol CRCs against baseline to preserve `/vendor_dlkm/*.ko` compatibility |

## Releases & Automated Builds

* **Full (`v6.6.164-full-*`)**: Includes the complete feature set above (BakaSU + Official Manager APK + SuSFS + Stealth Hardening + NoMount + Matching Metamodule + BBG + NTSync + Droidspaces + AmneziaWG + zstd 1.5.7 + BBRv3 + FQ + ADIOS + BORE 5.9.6 + ThinLTO/AutoFDO/MLGO/Oryon/Power/FS tweaks + NTFS3/SquashFS/CAKE/FQ_PIE/TTL/kTLS).
* **Pure (`v6.6.144-20261212-0308`)**: Minimal baseline containing only BakaSU + SuSFS.
* **Custom & Weekly Auto-Sync**:
  * Trigger **Run workflow** in GitHub Actions anytime to toggle individual features freely (accelerated by `ccache`).
  * A weekly scheduled check monitors `LineageOS/android_kernel_oneplus_sm8750` (`lineage-24.0` HEAD) alongside all kernel-relevant upstream component paths (`BakaSU/{kernel,manager}`, `SuSFS`, `NoMount/{kernel,userspace,module}`, `BBG`, `NTSync`, `Droidspaces KABI`, `AmneziaWG/src`, and `WildKernels/kernel_patches`) and automatically builds and publishes a new `Full` Release (complete with matching `NoMount-*-arm64.zip` metamodule and officially signed `BakaSU_*-arm64-v8a-release.apk`) **only when actual changes land** (you can also pin a specific `kernel_commit` manually when dispatching a build).

## Flashing Guide (Read Before Flashing)

1. **Back up first**: Always back up your active slot's `boot_a/b` and `init_boot_a/b` before flashing.
2. **Restore stock `init_boot` & install matching BakaSU Manager**: If you previously used a patched `init_boot` for KernelSU LKM, restore stock unpatched `init_boot` after flashing this built-in BakaSU kernel, and install the matching officially signed `BakaSU_*-arm64-v8a-release.apk` included in the same Release (SuSFS GUI is built into the manager—no third-party `susfs4ksu` userspace module required).
3. **How to flash**:
   * **On-device (recommended)**: Use **ReKernelFlasher** (or HorizonKernelFlasher) to back up `boot` and flash `AnyKernel3-*.zip` directly. The AnyKernel3 package bundles **64-bit `arm64-tools`** (required for 64-bit-only Snapdragon 8 Elite `SM8750`) and explicitly targets `BLOCK=boot;` (avoiding the 8 MB GKI 2.0 `init_boot` partition), replacing only `Image` while preserving your original DTB and boot header v4.
   * **Via PC (`fastboot boot` dry-run)**: Alternatively, unpack your stock `boot.img`, replace `Image`, repack, and test with `fastboot boot new_boot.img` to verify Wi-Fi, cellular, fingerprint, and touch before flashing permanently.
4. **Install matching NoMount metamodule**: After booting the new kernel, install the companion `NoMount-*-arm64.zip` from the same Release in BakaSU Manager so the `nm` CLI and WebUI match the built-in NoMount kernel driver at the exact same commit.

## Recommended SuSFS Hide Paths (LineageOS / Project Infinity X)

Inside BakaSU Manager's built-in **SuSFS** tab, add the following paths under **Path (`sus_path` / `--loop`)** and **Map (`sus_map`)** as needed:

* `/system/addon.d`
* `/system/framework/org.lineageos.platform-res.apk`
* `/system/framework/org.lineageos.platform.jar`
* `/system_ext/overlay/LineageFrameworksOverlay.apk`
* `/vendor/overlay/org.infinity.platform-res__infinity_ktm__auto_generated_rro_vendor.apk`
* `/product/overlay/framework-res__infinity_ktm__auto_generated_rro_product.apk`
