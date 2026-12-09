include $(TOPDIR)/rules.mk
include $(INCLUDE_DIR)/kernel.mk

PKG_NAME:=drm-xe
PKG_RELEASE:=1
PKG_LICENSE:=GPL-2.0
# xe-firmware: from linux-firmware, the tarball (and version) of OpenWrt's own firmware packages
PKG_SOURCE_URL:=@KERNEL/linux/kernel/firmware
PKG_SOURCE:=linux-firmware-20260221.tar.xz
PKG_HASH:=bd19acc4c1a02548e09d3df67f987fe6e378df735bab138c1d9e917962056d94

include $(INCLUDE_DIR)/package.mk

# Lunar Lake, Battlemage: GPUs only xe drives (i915 keeps the older ones, which xe
# only takes with force_probe)
define KernelPackage/drm-xe
  SUBMENU:=Video Support
  TITLE:=Intel Xe DRM support (Lunar Lake, Battlemage)
  DEPENDS:=@TARGET_x86_64 @DISPLAY_SUPPORT +kmod-drm-i915 +kmod-drm-sched +xe-firmware
  KCONFIG:=CONFIG_DRM_XE \
	CONFIG_DRM_XE_DISPLAY=y \
	CONFIG_DRM_XE_FORCE_PROBE="" \
	CONFIG_DRM_XE_WERROR=n \
	CONFIG_DRM_XE_DEBUG=n \
	CONFIG_DRM_XE_DEBUG_VM=n \
	CONFIG_DRM_XE_DEBUG_SRIOV=n \
	CONFIG_DRM_XE_DEBUG_MEM=n \
	CONFIG_DRM_XE_LARGE_GUC_BUFFER=n \
	CONFIG_DRM_XE_USERPTR_INVAL_INJECT=n \
	CONFIG_DRM_XE_JOB_TIMEOUT_MAX=10000 \
	CONFIG_DRM_XE_JOB_TIMEOUT_MIN=1 \
	CONFIG_DRM_XE_TIMESLICE_MAX=10000000 \
	CONFIG_DRM_XE_TIMESLICE_MIN=1 \
	CONFIG_DRM_XE_PREEMPT_TIMEOUT=640000 \
	CONFIG_DRM_XE_PREEMPT_TIMEOUT_MAX=10000000 \
	CONFIG_DRM_XE_PREEMPT_TIMEOUT_MIN=1 \
	CONFIG_DRM_XE_ENABLE_SCHEDTIMEOUT_LIMIT=y
  FILES:=$(LINUX_DIR)/drivers/gpu/drm/xe/xe.ko \
	$(LINUX_DIR)/drivers/gpu/drm/drm_gpuvm.ko
  AUTOLOAD:=$(call AutoProbe,drm_gpuvm xe)
endef

define KernelPackage/drm-xe/description
  Direct Rendering Manager (DRM) support for Intel Xe2 GPUs
endef

define Package/xe-firmware
  SECTION:=firmware
  CATEGORY:=Firmware
  TITLE:=Intel Xe GuC, HuC, GSC firmware (Lunar Lake, Battlemage)
endef

# just xe/ (the DMC firmware is in i915-firmware-dmc)
define Build/Prepare
	mkdir -p $(PKG_BUILD_DIR)
	$(HOST_TAR) -C $(PKG_BUILD_DIR) --strip-components=1 -xJf $(DL_DIR)/$(PKG_SOURCE) linux-firmware-20260221/xe
endef

define Build/Compile
endef

# the ones this kernel's xe asks for (xe_uc_fw.c)
define Package/xe-firmware/install
	$(INSTALL_DIR) $(1)/lib/firmware/xe
	$(INSTALL_DATA) $(addprefix $(PKG_BUILD_DIR)/xe/,lnl_guc_70.bin lnl_huc.bin lnl_gsc_1.bin bmg_guc_70.bin bmg_huc.bin) \
		$(1)/lib/firmware/xe/
endef

$(eval $(call KernelPackage,drm-xe))
$(eval $(call BuildPackage,xe-firmware))
