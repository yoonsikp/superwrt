include $(TOPDIR)/rules.mk

PKG_NAME:=d0-service
PKG_VERSION:=1
PKG_RELEASE:=1

include $(INCLUDE_DIR)/package.mk

define Package/d0-service
  SECTION:=utils
  CATEGORY:=Utilities
  TITLE:=Desktop slots: starts d0 (the compositor) and the desktops, shares sound
  # kmod-nft-bridge: meta (ibrname) in the bridge family, for br-lan-guard.nft
  # kmod-ipvlan, ip-full (ipvlan's mode, ip netns): for d0-net
  DEPENDS:=+kmod-nft-bridge +kmod-ipvlan +ip-full
  PKGARCH:=all
endef

define Package/d0-service/conffiles
/etc/config/d0
/etc/d0/sway_config
endef

Build/Compile:=

define Package/d0-service/install
	$(CP) ./files/* $(1)/
	# the desktops' folder (/srv/private/lxc): only root may enter /srv/private, since a
	# desktop's setuid programs are root's on the host too
	$(INSTALL_DIR) $(1)/srv/private
	chmod 700 $(1)/srv/private
endef

$(eval $(call BuildPackage,d0-service))
