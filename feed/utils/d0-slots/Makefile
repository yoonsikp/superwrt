include $(TOPDIR)/rules.mk

PKG_NAME:=d0-slots
PKG_VERSION:=1
PKG_RELEASE:=1

include $(INCLUDE_DIR)/package.mk

define Package/d0-slots
  SECTION:=utils
  CATEGORY:=Utilities
  TITLE:=Desktop slots: starts d0 (the compositor) and the desktops, shares sound
  DEPENDS:=+d0-base +lxc-start +lxc-stop +lxc-ls +socat +python3-light \
	+pulseaudio-daemon +pulseaudio-profiles +pulseaudio-tools
  PKGARCH:=all
endef

define Package/d0-slots/conffiles
/etc/config/d0
/etc/d0/sway_config
endef

Build/Compile:=

define Package/d0-slots/install
	$(CP) ./files/* $(1)/
endef

$(eval $(call BuildPackage,d0-slots))
