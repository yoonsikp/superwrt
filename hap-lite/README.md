# hAP lite (RB941-2nD) on OpenWrt 25.12.6

Images for the MikroTik RouterBOARD 941-2nD (hAP lite): QCA9533, 32 MiB
RAM, 16 MiB SPI NOR, 4 × 100M Ethernet, 2.4 GHz Wi-Fi.

OpenWrt supported this board up to 19.07 (ar71xx, `rb-941-2nd`). When
ar71xx went away, it was never ported to ath79, so 25.12 has no image for
it. Its SoC, kernel and flash layout are the same as the supported mAP lite
and hEX lite (ath79/mikrotik), so only the device description was missing:
`patches/0001-*.patch` adds it, using the board data from 19.07's
`mach-rbspi.c` (`rbhapl_setup`) and its board scripts.

| File | Purpose |
|---|---|
| `build.sh` | download the official 25.12.6 ImageBuilder (checked against `sha256sums`), add the device, build the images |
| `packages.txt` | packages on top of the ath79/mikrotik defaults (`build.sh -p`) |
| `patches/0001-*.patch` | the device for OpenWrt (`git am` on a v25.12.6 tree, or applied to the ImageBuilder by `build.sh`) |
| `include/` | Linux 6.12.112 headers the ImageBuilder doesn't carry: dt-bindings (device tree) and a few MIPS `asm/` headers (lzma-loader) |

## Build

Linux x86-64 (Debian/Ubuntu shown):

```sh
sudo apt install build-essential gawk zstd python3 file unzip wget gcc-mips-linux-gnu
hap-lite/build.sh
```

Takes a couple of minutes. Images land in `hap-lite/work/out/`:

| Image | Use |
|---|---|
| `…-941-2nd-initramfs-kernel.bin` | first install: netboot from RAM |
| `…-941-2nd-squashfs-sysupgrade.bin` | flash: RouterBOOT 6.x |
| `…-941-2nd-squashfs-sysupgrade-v7.bin` | flash: RouterBOOT 7.x |

Options: `-p FILE` other package list, `-F DIR` extra files (e.g. your
`etc/config`), `-I` skip the initramfs, `-w DIR` / `-o DIR` work and output
dirs. `REL=25.12.x` picks another 25.12 release (the patch and the checks
must still fit it; `build.sh` stops if they don't).

### What build.sh does

The kernel and every kmod are the **official** 25.12.6 binaries (ath79/mikrotik
builds one kernel for all its boards), so `apk add kmod-…` from the official
repositories works on the box. What's new:

1. The device tree, compiled with the ImageBuilder's own `dtc`. First it
   rebuilds the official mAP lite DTB and stops unless it comes out
   byte-identical (this checks the headers in `include/`).
2. The kernel: the official `vmlinuz` with that DTB in `.appended_dtb`,
   the same step OpenWrt uses (`append-dtb-elf`), checked the same way
   against the official mAP lite kernel.
3. The profile in the ImageBuilder (`.targetinfo`) and the two changed
   board scripts (switch layout, Wi-Fi calibration) as files in the image,
   because `base-files` comes prebuilt.
4. `make image`, giving the sysupgrade images with OpenWrt's normal
   metadata (`supported_devices`: `mikrotik,routerboard-941-2nd`).
5. The initramfs. The ImageBuilder can't build one (it has no
   `vmlinux-initramfs`), so `build.sh` takes the official mAP lite
   initramfs (same kernel, same default package set), unpacks its payload
   (kernel + initramfs + DTB), swaps in the hAP lite DTB, and packs it again
   the way OpenWrt does: `lzma -lc1 -lp2 -pb2`, checked to reproduce the
   official stream exactly, then OpenWrt's lzma-loader, built from the
   ImageBuilder's source with the stock cross gcc.

A full OpenWrt build works too: `git am hap-lite/patches/*.patch` on a
v25.12.6 tree, select *MikroTik RouterBOARD 941-2nD (hAP lite)* under
ath79/mikrotik.

## Board

| | |
|---|---|
| Ports | `1` (internet / PoE in) = WAN; `2`-`4` = LAN; all on the switch: `switch0` port 4 (PHY3) = WAN, ports 3/2/1 = LAN 2/3/4, CPU = port 0 (`eth0`) |
| Networks | `lan` = `eth0.1` (192.168.1.1), `wan` = `eth0.2` (DHCP) |
| MACs | WAN = `mac_base` (RouterOS's ether1), LAN = +1, Wi-Fi = +4 |
| LEDs | `green:user` (GPIO14): boot / failsafe / upgrade / running |
| Button | reset (GPIO16) |
| Wi-Fi | SoC WMAC (ath9k), calibration from RouterBOOT's `hard_config` |

## Install (first time, from RouterOS)

This is the usual OpenWrt-on-MikroTik install: netboot the initramfs, then
flash from it. RouterOS can be restored later with MikroTik's Netinstall.

1. In RouterOS, note the RouterBOOT version (*System → RouterBOARD*:
   *Current Firmware*): 6.x needs `sysupgrade.bin`, 7.x needs
   `sysupgrade-v7.bin` (sysupgrade refuses the wrong one). Set *Boot
   Device* to `try-ethernet-once-then-nand` (*System → RouterBOARD →
   Settings*), or hold the reset button while powering on, for about 20 s
   until the user LED goes off (RouterBOOT then looks for a netboot
   server).
2. On a PC, wired to port **1** (internet), with a fixed address
   192.168.1.10/24, serve the initramfs over BOOTP + TFTP, e.g.:
   ```sh
   sudo dnsmasq --no-daemon --listen-address=192.168.1.10 --bind-interfaces -p0 \
     --dhcp-authoritative --dhcp-range=192.168.1.100,192.168.1.200 --bootp-dynamic \
     --dhcp-boot=initramfs.bin --enable-tftp --tftp-root="$PWD"
   ```
   with `initramfs.bin` = `…-941-2nd-initramfs-kernel.bin` in that
   directory. Reboot the hAP lite; it fetches and starts it.
3. The initramfs comes up at 192.168.1.1. Its settings are the stock
   ones without the hAP lite's switch layout (they come with the flashed
   image), so the switch is left unconfigured and should answer on any
   port; move the cable to port 2-4 if port 1 doesn't.
   Copy the image and flash it:
   ```sh
   scp -O …-941-2nd-squashfs-sysupgrade.bin root@192.168.1.1:/tmp/   # or -v7.bin
   ssh root@192.168.1.1 sysupgrade -n /tmp/openwrt-*-sysupgrade*.bin
   ```
4. It reboots into OpenWrt from flash: 192.168.1.1 on ports 2-4, the
   uplink on port 1. Later updates: `sysupgrade` with the same kind of
   image (keeps settings).

## Status

- Built and checked here (no hAP lite at hand): the DTB and the kernel
  recipe reproduce the official mAP lite files exactly. The board scripts
  were run from the built rootfs under qemu-user and generate the
  19.07 layout: switch VLAN 1 = ports `1 2 3 0t` (LAN), VLAN 2 = `4 0t`
  (WAN), WAN MAC = base, LAN = +1, Wi-Fi = +4. The sysupgrade image
  is 7.5 MB of 16 MiB.
- **Not yet tested on a hAP lite.** Check on the first boot: all four ports
  (`swconfig dev switch0 show`), Wi-Fi (`dmesg | grep ath9k`, no "board ...
  is not supported" from the calibration script), the user LED, the reset
  button (failsafe).
- 32 MiB RAM is tight for 25.12 (OpenWrt recommends at least 64 MiB).
  The initramfs unpacks to about 14 MB of kernel + initramfs (the same as the
  official mAP lite one, which has 64 MiB). If the box runs out of memory
  during steps 2-3, the first thing to try is a smaller initramfs (a full
  build with fewer default packages). Once it's installed, `zram-swap` (in
  `packages.txt`) helps, and dropping `luci` frees the most.
