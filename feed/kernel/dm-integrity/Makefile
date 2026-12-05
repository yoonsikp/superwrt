include $(TOPDIR)/rules.mk
include $(INCLUDE_DIR)/kernel.mk

PKG_NAME:=dm-integrity
PKG_RELEASE:=1
PKG_LICENSE:=GPL-2.0

include $(INCLUDE_DIR)/package.mk

# dm-integrity as a signed module: OpenWrt has no package for it. Used by
# files-boot/etc/init.d/zram (zram swap with error correction). It selects
# ASYNC_XOR (its journal; async_tx/async_xor.ko, packaged by kmod-md-raid456)
# and DM_BUFIO (built in, kernel-config: dm-verity). BLK_DEV_INTEGRITY and
# crc32c are built into the x86/64 kernel already.
define KernelPackage/dm-integrity
  SUBMENU:=Block Devices
  TITLE:=Device mapper integrity target (dm-integrity)
  KCONFIG:= \
	CONFIG_DM_INTEGRITY \
	CONFIG_DM_AUDIT=n
  FILES:=$(LINUX_DIR)/drivers/md/dm-integrity.ko
  AUTOLOAD:=$(call AutoProbe,dm-integrity)
  DEPENDS:=+kmod-dm +kmod-md-raid456 +kmod-crypto-crc32c
endef

define KernelPackage/dm-integrity/description
  The device mapper "integrity" target: a checksum (tag) per block, kept on
  the device; a block whose data no longer matches its tag reads as an I/O
  error (EILSEQ) instead of the changed data.
endef

define Build/Prepare
endef

define Build/Compile
endef

$(eval $(call KernelPackage,dm-integrity))
