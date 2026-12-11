#
# OpenZFS for OpenWrt: kernel modules (kmod-zfs) and userspace (zfs, zfs-zdb)
# built from one source tree, the way Alpine's zfs + zfs-lts do it, but in a
# single --with-config=all pass against this build's kernel ($(LINUX_DIR)).
#
# Licence note: OpenZFS is CDDL; loading it taints the (GPL) kernel. Fine for
# your own builds, which is why OpenWrt itself does not ship it.
#
include $(TOPDIR)/rules.mk
include $(INCLUDE_DIR)/kernel.mk

PKG_NAME:=openzfs
PKG_VERSION:=2.4.5
PKG_RELEASE:=16

PKG_SOURCE:=zfs-$(PKG_VERSION).tar.gz
PKG_SOURCE_URL:=https://github.com/openzfs/zfs/releases/download/zfs-$(PKG_VERSION)
PKG_HASH:=d67b9492c4457e0825fe9265e5a5fd4d7563b0d0a75ca91e5bcf9674f1d3dfec
PKG_BUILD_DIR:=$(KERNEL_BUILD_DIR)/zfs-$(PKG_VERSION)

PKG_LICENSE:=CDDL-1.0
PKG_LICENSE_FILES:=LICENSE NOTICE

PKG_BUILD_PARALLEL:=1
PKG_INSTALL:=1

include $(INCLUDE_DIR)/package.mk

# OpenZFS 2.4.5 supports Linux 4.18 - 7.3 (META). 64-bit only in practice.
ZFS_ARCH_DEPENDS:=@(x86_64||aarch64)

define KernelPackage/zfs
  SUBMENU:=Filesystems
  TITLE:=OpenZFS kernel modules (spl, zfs)
  URL:=https://openzfs.org
  DEPENDS:=$(ZFS_ARCH_DEPENDS) +kmod-lib-zlib-deflate +kmod-lib-zlib-inflate
  FILES:= \
	$(PKG_BUILD_DIR)/module/spl.ko \
	$(PKG_BUILD_DIR)/module/zfs.ko
  AUTOLOAD:=$(call AutoLoad,40,spl zfs)
  # ARC at most 512 MiB (README "Memory (ARC)"), and no writes to a card swapped under an open pool (patch 105,
  # off upstream; README "Pulled disks"): /etc/modules.d/40-zfs gets both
  MODPARAMS.zfs:=zfs_arc_max=536870912 zfs_vdev_verify_uberblock=1
endef

define KernelPackage/zfs/description
 OpenZFS kernel modules. Built against this exact kernel; reinstall from the
 same build after every kernel change (vermagic).
 The ARC is capped at 512 MiB (zfs_arc_max in /etc/modules.d/40-zfs), and
 a disk whose medium changed under an open pool isn't written to
 (zfs_vdev_verify_uberblock, patch 105).
endef

define Package/zfs/Default
  SECTION:=utils
  CATEGORY:=Utilities
  SUBMENU:=Filesystem
  URL:=https://openzfs.org
endef

define Package/zfs
  $(call Package/zfs/Default)
  TITLE:=OpenZFS userspace tools (zfs, zpool, mount.zfs)
  DEPENDS:=$(ZFS_ARCH_DEPENDS) +kmod-zfs +libtirpc +libuuid +libblkid \
	+libudev-zero +zlib +libopenssl +libpthread +librt +blkid +jq
endef

define Package/zfs/description
 zfs and zpool commands, mount.zfs and the libzfs libraries. The init script
 imports all pools found and mounts their datasets at boot.
endef

define Package/zfs/conffiles
/etc/hostid
/etc/config/zfs
endef

define Package/zfs-zdb
  $(call Package/zfs/Default)
  TITLE:=OpenZFS debugging tools (zdb, zhack, zinject, zstream)
  DEPENDS:=+zfs
endef

define Package/zfs-zdb/description
 zdb, zhack and zinject for inspecting and repairing pools, zstream for
 inspecting and rewriting send streams, plus libzpool which they all use.
endef

# No udevd here: zpool create on a whole disk waits for the partition's
# device node, not for udev (patches/100-label-wait-without-udevd.patch)
TARGET_CFLAGS += -DZFS_NO_UDEV_WAIT

# --with-config=all: kernel modules and userspace in one configure/build.
# KERNEL_* are OpenZFS's own variables for cross-building the modules
# (config/kernel.m4, module/Makefile.in).
# KERNEL_CC must be set: without it OpenZFS runs its kernel-compiler checks
# (-Winfinite-recursion, -Wno-format-zero-length, -fno-ipa-sra) with the
# host's plain "gcc" and the target CFLAGS. On an ARM build host that check
# fails, the matching #pragma in module/lua/ldo.c is left out, and gcc 14
# then stops with -Werror=infinite-recursion. Without "ccache" (CONFIG_CCACHE
# makes KERNEL_CC "ccache ...-gcc"; config/kernel.m4 passes it unquoted).
CONFIGURE_ARGS += \
	--with-config=all \
	--with-linux="$(LINUX_DIR)" \
	--with-linux-obj="$(LINUX_DIR)" \
	--with-tirpc \
	--with-mounthelperdir=/sbin \
	--with-udevdir=/lib/udev \
	--with-dracutdir=/usr/lib/dracut \
	--disable-pyzfs \
	--disable-systemd \
	--disable-sysvinit \
	--disable-pam \
	--disable-nls \
	--disable-static \
	--without-libunwind \
	KERNEL_CC="$(filter-out ccache,$(KERNEL_CC))" \
	KERNEL_CROSS_COMPILE="$(KERNEL_CROSS)" \
	KERNEL_ARCH="$(LINUX_KARCH)"

# Userspace only: SUBDIRS=include leaves out module/, so "make install" does
# not run modules_install or a host depmod. The .ko files are packaged
# straight from the build dir by KernelPackage/zfs.
define Build/Install
	$(MAKE) -C $(PKG_BUILD_DIR) \
		DESTDIR="$(PKG_INSTALL_DIR)" SUBDIRS=include install
endef

define Package/zfs/install
	$(INSTALL_DIR) $(1)/usr/sbin $(1)/sbin $(1)/usr/lib
	$(INSTALL_BIN) \
		$(PKG_INSTALL_DIR)/usr/sbin/zfs \
		$(PKG_INSTALL_DIR)/usr/sbin/zpool \
		$(PKG_INSTALL_DIR)/usr/sbin/zgenhostid \
		$(1)/usr/sbin/
	$(INSTALL_BIN) $(PKG_INSTALL_DIR)/sbin/mount.zfs $(1)/sbin/
	$(CP) \
		$(PKG_INSTALL_DIR)/usr/lib/libnvpair.so* \
		$(PKG_INSTALL_DIR)/usr/lib/libuutil.so* \
		$(PKG_INSTALL_DIR)/usr/lib/libzfs.so* \
		$(PKG_INSTALL_DIR)/usr/lib/libzfs_core.so* \
		$(PKG_INSTALL_DIR)/usr/lib/libzfsbootenv.so* \
		$(1)/usr/lib/
	# /etc/zfs -> /tmp: zpool.cache is written holding every pool's lock, so never to the overlay (a
	# suspended pool's in the RAM layout); boot imports by scanning, not from it. /tmp is there from the
	# start (a missing folder fails the write, which leaves a config update queued that blocks every
	# zpool command, spa_namespace_lock, once a pool is suspended)
	$(INSTALL_DIR) $(1)/etc/init.d $(1)/etc/uci-defaults $(1)/lib/upgrade/keep.d $(1)/etc/config
	$(LN) ../tmp $(1)/etc/zfs
	$(INSTALL_BIN) ./files/zfs.init $(1)/etc/init.d/zfs
	$(INSTALL_CONF) ./files/zfs.config $(1)/etc/config/zfs
	$(INSTALL_BIN) ./files/zfs.defaults $(1)/etc/uci-defaults/90-zfs-hostid
	$(INSTALL_DATA) ./files/zfs.keep $(1)/lib/upgrade/keep.d/zfs
	# the feature set for zpool create -o compatibility=openzfs-2.4 (the RAM layout's overlay pool)
	$(INSTALL_DIR) $(1)/usr/share/zfs/compatibility.d
	$(INSTALL_DATA) $(PKG_BUILD_DIR)/cmd/zpool/compatibility.d/openzfs-2.4 $(1)/usr/share/zfs/compatibility.d/
	$(INSTALL_DIR) $(1)/etc/hotplug.d/block
	$(INSTALL_DATA) ./files/media-poll.hotplug $(1)/etc/hotplug.d/block/01-media-poll
	$(INSTALL_DATA) ./files/by-partuuid.hotplug $(1)/etc/hotplug.d/block/20-by-partuuid
	$(INSTALL_DATA) ./files/zfs-resume.hotplug $(1)/etc/hotplug.d/block/90-zfs-resume
endef

define Package/zfs-zdb/install
	$(INSTALL_DIR) $(1)/usr/sbin $(1)/usr/lib
	$(INSTALL_BIN) \
		$(PKG_INSTALL_DIR)/usr/sbin/zdb \
		$(PKG_INSTALL_DIR)/usr/sbin/zhack \
		$(PKG_INSTALL_DIR)/usr/sbin/zinject \
		$(PKG_INSTALL_DIR)/usr/sbin/zstream \
		$(1)/usr/sbin/
	$(CP) $(PKG_INSTALL_DIR)/usr/lib/libzpool.so* $(1)/usr/lib/
endef

$(eval $(call KernelPackage,zfs))
$(eval $(call BuildPackage,zfs))
$(eval $(call BuildPackage,zfs-zdb))
