# zram with error correction (README "Memory"): kmod-zram's zram.ko, built
# from the kernel's own zram sources with patches/ (a CRC32 and Reed-Solomon
# parity with every stored page; bytes changed in RAM are corrected when the
# page is read). A drop-in for kmod-zram: same module (zram.ko, with
# zsmalloc.ko), same /dev/zramN and sysfs, plus fec_roots and fec_stat in
# /sys/block/zramN; it provides kmod-zram, so zram-swap takes it.
include $(TOPDIR)/rules.mk
include $(INCLUDE_DIR)/kernel.mk

PKG_NAME:=zram-ecc
PKG_RELEASE:=1
PKG_LICENSE:=GPL-2.0-only

include $(INCLUDE_DIR)/package.mk

# Parity bytes per codeword of up to 255 bytes for every zram device (new
# and after a reset): corrects half as many wrong bytes per codeword. 8: 4
# wrong bytes in each 255 (247 data), about 4% more zram memory. 0: off;
# 2-32. At runtime: /sys/block/zramN/fec_roots before disksize, or the
# module parameter zram.fec_roots.
ZRAM_ECC_ROOTS:=8

# The Reed-Solomon library (lib/reed_solomon) with its decoder: built into
# this kernel with dm-verity FEC (kernel-config), so kmod-reed-solomon is
# empty here; the module has its own encoder. Same compressors as kmod-zram.
define KernelPackage/zram-ecc
  SUBMENU:=Other modules
  TITLE:=ZRAM with error correction (Reed-Solomon)
  DEPENDS:= \
	+(KERNEL_ZRAM_BACKEND_LZO||KERNEL_ZRAM_DEF_COMP_LZORLE||KERNEL_ZRAM_DEF_COMP_LZO):kmod-lib-lzo \
	+(KERNEL_ZRAM_BACKEND_LZ4||KERNEL_ZRAM_DEF_COMP_LZ4):kmod-lib-lz4 \
	+(KERNEL_ZRAM_BACKEND_LZ4HC||KERNEL_ZRAM_DEF_COMP_LZ4HC):kmod-lib-lz4hc \
	+(KERNEL_ZRAM_BACKEND_ZSTD||KERNEL_ZRAM_DEF_COMP_ZSTD):kmod-lib-zstd \
	+kmod-reed-solomon
  KCONFIG:= \
	CONFIG_ZSMALLOC \
	CONFIG_ZRAM \
	CONFIG_ZRAM_DEBUG=n \
	CONFIG_ZRAM_WRITEBACK=n \
	CONFIG_ZRAM_MULTI_COMP=n \
	CONFIG_ZSMALLOC_STAT=n
  FILES:= \
	$(LINUX_DIR)/mm/zsmalloc.ko \
	$(PKG_BUILD_DIR)/zram.ko
  AUTOLOAD:=$(call AutoLoad,20,zsmalloc zram)
  PROVIDES:=kmod-zram
  CONFLICTS:=kmod-zram
endef

define KernelPackage/zram-ecc/description
 Compressed RAM block device (zram) with error correction: a CRC32 and
 Reed-Solomon parity with every stored page, so bit flips in RAM are
 corrected when a page is read back, and a page that can't be corrected
 fails the read instead of returning wrong data. Counters in
 /sys/block/zramN/fec_stat.
endef

# the running kernel's zram sources, so they always match it; a kernel
# update the patch doesn't apply to stops the build here
define Build/Prepare
	mkdir -p $(PKG_BUILD_DIR)
	$(CP) $(LINUX_DIR)/drivers/block/zram/*.[ch] $(PKG_BUILD_DIR)/
	$(CP) ./src/Kbuild $(PKG_BUILD_DIR)/
	$(Build/Patch)
endef

define Build/Compile
	+$(KERNEL_MAKE) M="$(PKG_BUILD_DIR)" ZRAM_ECC_ROOTS=$(ZRAM_ECC_ROOTS) modules
endef

$(eval $(call KernelPackage,zram-ecc))
