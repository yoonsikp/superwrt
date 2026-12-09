include $(TOPDIR)/rules.mk

PKG_NAME:=d0-slots
PKG_VERSION:=1
PKG_RELEASE:=1

include $(INCLUDE_DIR)/package.mk

define Package/d0-slots
  SECTION:=utils
  CATEGORY:=Utilities
  TITLE:=Desktop slots: starts d0 (the compositor) and the desktops, shares sound
  DEPENDS:=+d0-base
  # from the official repositories, not built here (EXTRA_DEPENDS wants a version each)
  EXTRA_DEPENDS:=lxc-start (>=0), lxc-stop (>=0), lxc-ls (>=0), socat (>=0), python3-light (>=0), \
	pulseaudio-daemon (>=0), pulseaudio-profiles (>=0), pulseaudio-tools (>=0)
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
