include $(TOPDIR)/rules.mk
include $(INCLUDE_DIR)/kernel.mk

PKG_NAME:=hid-multitouch-custom
PKG_RELEASE:=1
PKG_LICENSE:=GPL-2.0

include $(INCLUDE_DIR)/package.mk

define KernelPackage/hid-multitouch-custom
  SUBMENU:=Other modules
  TITLE:=HID Multitouch Custom Support
  KCONFIG:=CONFIG_HID_MULTITOUCH
  FILES:=$(LINUX_DIR)/drivers/hid/hid-multitouch.ko
  AUTOLOAD:=$(call AutoLoad,61,hid-multitouch)
  DEPENDS:=+kmod-hid
endef

define KernelPackage/hid-multitouch-custom/description
  This package enables the Linux kernel's native HID Multitouch driver,
  allowing for USB and I2C touchscreens and multi-touch pads.
endef

define Build/Prepare
endef

define Build/Compile
endef

$(eval $(call KernelPackage,hid-multitouch-custom))
