include $(TOPDIR)/rules.mk

PKG_NAME:=vtguard
PKG_RELEASE:=2
PKG_LICENSE:=GPL-2.0-only

include $(INCLUDE_DIR)/package.mk

define Package/vtguard
  SECTION:=utils
  CATEGORY:=Utilities
  TITLE:=Lock the console VT and keyboard while a program runs
endef

define Package/vtguard/description
 vtguard CMD runs CMD with VT switching locked and the console keyboard off,
 so a graphical session started from the console (e.g. sway in a container)
 doesn't also type into the console. Restores the console afterwards.
endef

define Build/Prepare
	$(INSTALL_DIR) $(PKG_BUILD_DIR)
	$(CP) ./src/* $(PKG_BUILD_DIR)/
endef

define Build/Compile
	$(TARGET_CC) $(TARGET_CPPFLAGS) $(TARGET_CFLAGS) $(TARGET_LDFLAGS) \
		-Wall -o $(PKG_BUILD_DIR)/vtguard $(PKG_BUILD_DIR)/vtguard.c
endef

define Package/vtguard/install
	$(INSTALL_DIR) $(1)/usr/sbin
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/vtguard $(1)/usr/sbin/
endef

$(eval $(call BuildPackage,vtguard))
