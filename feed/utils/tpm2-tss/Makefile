include $(TOPDIR)/rules.mk

PKG_NAME:=tpm2-tss
PKG_VERSION:=4.1.3
PKG_RELEASE:=1

PKG_SOURCE:=$(PKG_NAME)-$(PKG_VERSION).tar.gz
PKG_SOURCE_URL:=https://github.com/tpm2-software/tpm2-tss/releases/download/$(PKG_VERSION)
PKG_HASH:=37f1580200ab78305d1fc872d89241aaee0c93cbe85bc559bf332737a60d3be8

PKG_LICENSE:=BSD-2-Clause
PKG_LICENSE_FILES:=LICENSE
PKG_INSTALL:=1
PKG_BUILD_PARALLEL:=1

include $(INCLUDE_DIR)/package.mk

define Package/libtss2
  SECTION:=libs
  CATEGORY:=Libraries
  TITLE:=TPM 2.0 software stack (ESYS, SYS, MU, RC, device TCTI)
  URL:=https://github.com/tpm2-software/tpm2-tss
  DEPENDS:=+libopenssl
endef

CONFIGURE_ARGS += \
	--with-crypto=ossl \
	--disable-fapi --disable-policy --disable-unit --disable-integration --disable-doxygen-doc \
	--disable-tcti-mssim --disable-tcti-swtpm --disable-tcti-pcap --disable-tcti-libtpms \
	--disable-tcti-cmd --disable-tcti-spi-helper --disable-tcti-spi-ltt2go --disable-tcti-spidev \
	--disable-tcti-spi-ftdi --disable-tcti-i2c-helper --disable-tcti-i2c-ftdi \
	--with-udevrulesdir=no --with-sysusersdir=no --with-tmpfilesdir=no

define Build/InstallDev
	$(INSTALL_DIR) $(1)/usr/include $(1)/usr/lib/pkgconfig
	$(CP) $(PKG_INSTALL_DIR)/usr/include/tss2 $(1)/usr/include/
	$(CP) $(PKG_INSTALL_DIR)/usr/lib/libtss2-*.so* $(1)/usr/lib/
	$(CP) $(PKG_INSTALL_DIR)/usr/lib/pkgconfig/tss2-*.pc $(1)/usr/lib/pkgconfig/
endef

define Package/libtss2/install
	$(INSTALL_DIR) $(1)/usr/lib
	$(CP) $(PKG_INSTALL_DIR)/usr/lib/libtss2-*.so.* $(1)/usr/lib/
endef

$(eval $(call BuildPackage,libtss2))
