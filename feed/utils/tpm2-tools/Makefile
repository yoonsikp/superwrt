include $(TOPDIR)/rules.mk

PKG_NAME:=tpm2-tools
PKG_VERSION:=5.7
PKG_RELEASE:=1

PKG_SOURCE:=$(PKG_NAME)-$(PKG_VERSION).tar.gz
PKG_SOURCE_URL:=https://github.com/tpm2-software/tpm2-tools/releases/download/$(PKG_VERSION)
PKG_HASH:=3810d36b5079256f4f2f7ce552e22213d43b1031c131538df8a2dbc3c570983a

PKG_LICENSE:=BSD-3-Clause
PKG_LICENSE_FILES:=docs/LICENSE
PKG_INSTALL:=1
PKG_BUILD_PARALLEL:=1
PKG_BUILD_DEPENDS:=tpm2-tss

include $(INCLUDE_DIR)/package.mk

define Package/tpm2-tools
  SECTION:=utils
  CATEGORY:=Utilities
  TITLE:=TPM 2.0 command line tools
  URL:=https://github.com/tpm2-software/tpm2-tools
  DEPENDS:=+libtss2 +libopenssl +libcurl
endef

CONFIGURE_ARGS += --disable-fapi --disable-unit --disable-hardening

define Package/tpm2-tools/install
	$(INSTALL_DIR) $(1)/usr/bin
	$(INSTALL_BIN) $(PKG_INSTALL_DIR)/usr/bin/tpm2 $(1)/usr/bin/
	for t in createprimary createpolicy create load unseal pcrread; do ln -s tpm2 $(1)/usr/bin/tpm2_$$$$t; done
endef

$(eval $(call BuildPackage,tpm2-tools))
