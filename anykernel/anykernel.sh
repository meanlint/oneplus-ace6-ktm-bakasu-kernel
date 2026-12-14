### AnyKernel3 Ramdisk Mod Script
## OnePlus Ace 6 (PLQ110 / ktm / sm8750) - Kernel Image only (preserves DTB & boot header v4)

properties() { '
kernel.string=OnePlus Ace 6 (ktm) 6.6.164-android15-8 BakaSU + SuSFS
do.devicecheck=0
do.modules=0
do.systemless=1
do.cleanup=1
do.cleanuponabort=0
device.name1=ktm
device.name2=OP6113L1
device.name3=PLQ110
supported.versions=
supported.patchlevels=
supported.vendorpatchlevels=
'; }

BLOCK=boot;
IS_SLOT_DEVICE=1;
RAMDISK_COMPRESSION=auto;
PATCH_VBMETA_FLAG=auto;
NO_MAGISK_CHECK=1;

. tools/ak3-core.sh;

split_boot;
flash_boot;
