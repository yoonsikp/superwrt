#
# nvdriver (QuixiAI): an open-source, mostly Rust (#![no_std]) kernel driver
# for NVIDIA GPUs that speaks the interface of NVIDIA's own kernel driver
# (580.178.04), so NVIDIA's unmodified userspace (libcuda, NVML, NVENC/NVDEC)
# works on top of it. Here for compute and video in the desktop containers;
# it does not drive a display (see README.md). Not packaged: nvidia_rs_drm
# (a DRM card without outputs, which desktop0's udev-seat.sh would pick over
# simpledrm for sway's seat), nvidia_rs_peermem (needs InfiniBand) and the
# bridges for NVIDIA's stock nvidia-uvm/nvidia-modeset modules.
#
# Build host: a Rust toolchain with the x86_64-unknown-none target, the
# version pinned by the source's rust-toolchain.toml (README.md), and python3.
#
include $(TOPDIR)/rules.mk
include $(INCLUDE_DIR)/kernel.mk

PKG_NAME:=nvdriver
PKG_RELEASE:=1

PKG_SOURCE_PROTO:=git
PKG_SOURCE_URL:=https://github.com/QuixiAI/nvdriver.git
PKG_SOURCE_DATE:=2026-12-02
PKG_SOURCE_VERSION:=db720ba4a63275b30f604d574908a641638ff354
# The git commit pins the source; no tarball hash (OpenWrt's repacked
# archive depends on the host's zstd)
PKG_MIRROR_HASH:=skip
PKG_BUILD_DIR:=$(KERNEL_BUILD_DIR)/$(PKG_NAME)-$(PKG_VERSION)

# Rust core MIT; the kernel C shims "Dual MIT/GPL"
PKG_LICENSE:=MIT GPL-2.0
PKG_LICENSE_FILES:=LICENSE NOTICE.txt

include $(INCLUDE_DIR)/package.mk

NVDRIVER_DEPENDS:=@(x86_64||aarch64)

define KernelPackage/nvdriver
  SUBMENU:=Video Support
  TITLE:=nvdriver NVIDIA GPU driver (nvidia_rs, with UVM)
  URL:=https://github.com/QuixiAI/nvdriver
  DEPENDS:=$(NVDRIVER_DEPENDS)
  FILES:=$(PKG_BUILD_DIR)/kernel-open/nvidia_rs.ko
endef

define KernelPackage/nvdriver/description
 nvidia_rs.ko: RM API and UVM for NVIDIA's unmodified userspace (CUDA,
 NVML, NVENC/NVDEC), as /dev/nvidia-rs-rmapi-ctl, /dev/nvidia-rs-rmapi-gpuN
 and /dev/nvidia-rs-uvm. Not loaded at boot: it takes every NVIDIA GPU
 (pci_target=*), also one that shows the screen through simpledrm.
 Load with "modprobe nvidia_rs", or at boot with /etc/modules.d.
 Needs NVIDIA's GSP firmware in /lib/firmware/nvidia/ (not included).
endef

# The user-facing nodes 0666, as the driver asks (procd makes them 0600)
define KernelPackage/nvdriver/install
	$(INSTALL_DIR) $(1)/etc/hotplug.d/misc
	$(INSTALL_DATA) ./files/nvdriver.hotplug $(1)/etc/hotplug.d/misc/50-nvdriver
endef

define KernelPackage/nvdriver-modeset
  SUBMENU:=Video Support
  TITLE:=nvdriver modeset interface (nvidia_rs_modeset)
  URL:=https://github.com/QuixiAI/nvdriver
  DEPENDS:=+kmod-nvdriver
  FILES:=$(PKG_BUILD_DIR)/kernel-open/nvidia_rs_modeset.ko
endef

define KernelPackage/nvdriver-modeset/description
 nvidia_rs_modeset.ko: /dev/nvidia-rs-modeset, the device node that
 NVIDIA's userspace opens as /dev/nvidia-modeset.
endef

# utils.mk picks the hardening flags (retpoline, IBT, ...) from
# $(LINUX_DIR)/.config. rustc: rustup's toolchain for the source's
# rust-toolchain.toml, or NVDRIVER_RUSTC=/path/to/rustc (make or environment)
NVDRIVER_RUST_TARGET:=$(ARCH)-unknown-none
NVDRIVER_MAKE_FLAGS = \
	KERNEL_SOURCES="$(LINUX_DIR)" \
	KERNEL_OUTPUT="$(LINUX_DIR)" \
	NV_RS_ARCH="$(ARCH)" \
	LD="$(TARGET_CROSS)ld" \
	AR="$(TARGET_CROSS)ar" \
	NM="$(TARGET_CROSS)nm" \
	OBJCOPY="$(TARGET_CROSS)objcopy"

# 0. A rustc with the bare-metal target, else stop here with how to get one
#    (CONFIG_ALL_KMODS builds this package on every run: IGNORE_ERRORS=m in
#    build.sh then skips it on a host without Rust)
# 1. The Rust core: one relocatable object (kernel-open/nvidia/nv-rust.o_binary)
# 2. Kbuild: the C shims linked with it into the modules
define Build/Compile
	cd $(PKG_BUILD_DIR) && \
	rustc=$$$${NVDRIVER_RUSTC:-$$$$(PATH="$$$$HOME/.cargo/bin:$$$$PATH" rustup which rustc 2>/dev/null)}; \
	if [ ! -x "$$$$rustc" ] || \
	   [ ! -d "$$$$("$$$$rustc" --print sysroot)/lib/rustlib/$(NVDRIVER_RUST_TARGET)" ]; then \
		echo "nvdriver: needs rustc $$$$(sed -n 's/^channel *= *"\([^"]*\)".*/\1/p' rust-toolchain.toml) with $(NVDRIVER_RUST_TARGET):" >&2; \
		echo "  rustup toolchain install $$$$(sed -n 's/^channel *= *"\([^"]*\)".*/\1/p' rust-toolchain.toml) --profile minimal --target $(NVDRIVER_RUST_TARGET)" >&2; \
		exit 1; \
	fi; \
	$(MAKE) -C src/nvidia $(NVDRIVER_MAKE_FLAGS) RUSTC="$$$$rustc" all
	$(KERNEL_MAKE) M="$(PKG_BUILD_DIR)/kernel-open" modules
endef

$(eval $(call KernelPackage,nvdriver))
$(eval $(call KernelPackage,nvdriver-modeset))
