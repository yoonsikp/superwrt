include $(TOPDIR)/rules.mk

# d0's root filesystem, built by lxc/desktop0/build-rootfs.sh (it prints these two)
PKG_NAME:=d0-base
PKG_VERSION:=2026.12.09~3a99a93
PKG_HASH:=833343bdc0784aa1102254f7b1da321b4f324774f23bf826258cce71d55f4c2f
PKG_RELEASE:=1

TAG:=$(subst ~,-,$(PKG_VERSION))
PKG_SOURCE:=d0-base-$(TAG).tar.zst
PKG_SOURCE_URL:=https://github.com/yoonsikp/superwrt/releases/download/d0-base-$(TAG)

include $(INCLUDE_DIR)/package.mk

TAR_CMD=$(HOST_TAR) -C $(1) $(TAR_OPTIONS)   # the archive holds rootfs/

define Package/d0-base
  SECTION:=utils
  CATEGORY:=Utilities
  TITLE:=d0, the compositor container: Alpine with sway, used from /rom
  DEPENDS:=@TARGET_x86_64
endef

# Alpine's binaries, as built
STRIP:=:
RSTRIP:=:
Build/Compile:=

define Package/d0-base/install
	$(INSTALL_DIR) $(1)/usr/share/lxc-system/d0
	$(INSTALL_DATA) ./files/config $(1)/usr/share/lxc-system/d0/
	$(CP) $(PKG_BUILD_DIR)/rootfs $(1)/usr/share/lxc-system/d0/
endef

$(eval $(call BuildPackage,d0-base))
