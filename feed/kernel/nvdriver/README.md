# nvdriver on this OpenWrt build

Package: `feed/kernel/nvdriver/`, [QuixiAI/nvdriver](https://github.com/QuixiAI/nvdriver)
pinned to commit `db720ba4` (2026-12-02). An open-source kernel driver for
NVIDIA GPUs, a Rust (`#![no_std]`) core in a small C shim, that offers the
interface of NVIDIA's own kernel driver 580.178.04: NVIDIA's unmodified
userspace (`libcuda`, NVML/`nvidia-smi`, NVENC/NVDEC) runs on top of it.

Here it's for **compute and video in the desktop containers** (CUDA, NVENC
for Sunshine, NVDEC/NVENC for a media server). It does **not** drive a
display, so the screen stays on simpledrm (or an Intel/AMD GPU). NVIDIA's
userspace is glibc, so it runs in a glibc container (Debian, Fedora), not on
the host or in desktop0 (musl).

| Package | Module | What |
|---|---|---|
| `kmod-nvdriver` | `nvidia_rs.ko` | RM API + UVM: `/dev/nvidia-rs-rmapi-ctl`, `/dev/nvidia-rs-rmapi-gpuN`, `/dev/nvidia-rs-uvm`, `/proc/driver/nvidia`; hotplug script that makes those nodes 0666 |
| `kmod-nvdriver-modeset` | `nvidia_rs_modeset.ko` | `/dev/nvidia-rs-modeset` (opened as `/dev/nvidia-modeset`) |

Not packaged:
- `nvidia_rs_drm`: a DRM card (GEM, PRIME, syncobj) with no outputs, on the
  NVIDIA GPU. desktop0's `udev-seat.sh` would count it as another GPU and
  leave simpledrm out of sway's seat: on a machine whose screen is on the
  NVIDIA GPU, sway would get a card it can't show anything on.
- `nvidia_rs_peermem` (GPUDirect RDMA; this kernel has no InfiniBand).
- `uvm_bridge`/`modeset_bridge`: only for loading NVIDIA's stock
  `nvidia-uvm.ko`/`nvidia-modeset.ko` on top.

## Status: read this first

- Young project, a single large commit at the pinned version. Verified by its
  author on Tesla V100 (Volta); RTX 3090, RTX 3050 Ti Laptop and RTX 4060 are
  listed as verified for the GSP path; other GPUs and display-attached GPUs
  are "verified offline" only (upstream README, "Known Limitations").
- It runs in the kernel. Lockdown and module signing only make sure this is
  the module you built; a bug in it is a kernel bug, with full access.
- Its device nodes are reachable from every container you give them to, and
  their ioctls go into this driver: a bigger kernel surface than the render
  node.

## Build

The build host needs Rust at the version in the source's
`rust-toolchain.toml` (1.100.0), with the bare-metal target, and python3:

```sh
rustup toolchain install 1.100.0 --profile minimal --target x86_64-unknown-none
```

`rustup` picks that toolchain from the source tree by itself; another rustc:
`NVDRIVER_RUSTC=/path/to/rustc ./build.sh`. The package checks this first and
stops with the command above if it's missing. With `CONFIG_ALL_KMODS` in
`diffconfig` it's built on every `build.sh` run; on a host without Rust,
`IGNORE_ERRORS=m` skips it and the rest of the build goes on.

The modules are built against this kernel's `.config` (retpoline etc. are
picked up from it) and signed when packaged like every other kmod
(`patches/0002-*`). Tested: the modules build and link, with no unresolved
symbols, against Linux 6.12.112 configured from OpenWrt 25.12.6's x86/64
kernel configs, this repo's `kernel-config` and `diffconfig` (outside
OpenWrt's build system; not yet loaded on hardware).

Into the image: add `kmod-nvdriver` (and `kmod-nvdriver-modeset`) to
`packages.txt`.

## Firmware (not included)

NVIDIA's GSP firmware for Turing and newer goes in `/lib/firmware`, at the
names the driver asks for (from NVIDIA's 580.178.04 driver package):

```
nvidia/580.178.04/gsp_tu10x.bin     Turing
nvidia/580.178.04/gsp_ga10x.bin     Ampere, Ada, Hopper, Blackwell
```

plus a few small boot images per chip (e.g. `nvidia/ad102/gsp/booter_load-580.bin`);
the log (`logread | grep nvidia_rs`) names any that are missing. Maxwell,
Pascal and Volta need firmware packs extracted from NVIDIA's package with the
project's `tools/extract_gv100_firmware.py` (`nvidia-rs/580.178.04/*.fw`).

The two GSP images are large (tens of MB), so put them in the image with an
extra files directory (`image.sh -F ~/nv-firmware`, raise `-r` if needed),
not on the 128 MiB overlay. The GPU checks NVIDIA's signature on them itself.

## Loading

Not loaded at boot: `nvidia_rs` takes every NVIDIA GPU it finds
(`pci_target=*`), also the one that shows the screen through simpledrm, and
it doesn't take the screen over from simpledrm (expect a black or broken
picture on a machine whose only GPU is the NVIDIA one). Load it by hand, or
at boot for one GPU only:

```sh
lspci -nn | grep -i nvidia                       # its PCI address, e.g. 01:00.0
echo 'nvidia_rs pci_target=0000:01:00.0 unpriv_profiling=0' > /etc/modules.d/60-nvdriver
echo 'nvidia_rs_modeset' >> /etc/modules.d/60-nvdriver
```

Defaults worth knowing (all module parameters: `modinfo nvidia_rs` on the
build host, or the upstream README):

- `unpriv_profiling=1`: GPU performance counters for non-root processes.
  `0` is the stock driver's behavior.
- `v100_hbm_ndiv=82`: on Tesla V100 / CMP 100-210 only, raises the HBM2 clock
  to 1107 MHz (stock 877.5 MHz); `0` for stock clocks. Upstream has a report
  of hangs and NaN results at the raised clock on one card.
- `driver_version=580.178.04`: the version NVIDIA's userspace sees; the
  container's userspace must be that version.

## In a container

The container needs NVIDIA's 580.178.04 userspace (libraries only, no kernel
module), and the device nodes under NVIDIA's names. In the container's LXC
config (for an unprivileged container like `lxc/desktop/desktop1.lxc.template`):

```
# misc devices: major 10, minors given out at load time
lxc.cgroup2.devices.allow = c 10:* rwm
lxc.mount.entry = /dev/nvidia-rs-rmapi-ctl dev/nvidiactl none bind,optional,create=file 0 0
lxc.mount.entry = /dev/nvidia-rs-rmapi-gpu0 dev/nvidia0 none bind,optional,create=file 0 0
lxc.mount.entry = /dev/nvidia-rs-uvm dev/nvidia-uvm none bind,optional,create=file 0 0
lxc.mount.entry = /dev/nvidia-rs-modeset dev/nvidia-modeset none bind,optional,create=file 0 0
```

`c 10:*` is fine for an unprivileged container: it can't create device
nodes, so it only reaches the ones mounted in. A privileged container could
create any misc device with it (`/dev/mapper/control`, `/dev/kvm`, ...);
there, allow the exact numbers instead (`cat /sys/class/misc/nvidia-rs-uvm/dev`
after loading, the same on every boot with the same modules).

Not tested here yet. NVML (`nvidia-smi`) also looks at `/sys/module/nvidia`,
which doesn't exist with this driver (it's `/sys/module/nvidia_rs`); upstream
works around that with `tools/rmapi_namespace_launcher.py`.

## Updating

Change `PKG_SOURCE_VERSION` (and `PKG_SOURCE_DATE`) in the Makefile, then
`./build.sh`. Check the new `rust-toolchain.toml` for the Rust version.
