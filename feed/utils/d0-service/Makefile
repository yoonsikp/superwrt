include $(TOPDIR)/rules.mk

PKG_NAME:=d0-service
PKG_VERSION:=1
PKG_RELEASE:=1

include $(INCLUDE_DIR)/package.mk

define Package/d0-service
  SECTION:=utils
  CATEGORY:=Utilities
  TITLE:=Desktop slots: starts d0 (the compositor) and the desktops, shares sound
  PKGARCH:=all
endef

define Package/d0-service/conffiles
/etc/config/d0-service
/etc/d0/sway_config
endef

Build/Compile:=

define Package/d0-service/install
	$(CP) ./files/* $(1)/
endef

$(eval $(call BuildPackage,d0-service))
