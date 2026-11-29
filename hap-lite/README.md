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
| `packages-noluci.txt` | without LuCI/uhttpd (ssh only, more free RAM), with `wpad-mesh-wolfssl` (802.11s mesh, WPA3) instead of `wpad-basic-mbedtls`: `build.sh -p hap-lite/packages-noluci.txt` |
| `files-no-console/` | `/etc/inittab` without the serial console login (`askfirst`); kept by sysupgrade, so edit the box's own `/etc/inittab` when keeping settings |
| `files-debug-log/` | a log of everything (boot log, memory, switch, `hard_config`) saved to `/root/debug/` at 1, 3 and 6 minutes after each boot; `/etc/init.d/superwrt-debug disable` turns it off |
| `files-debug/` | debug only: all 4 ports LAN, no WAN ("Debug image") |
| `source/` | **the build to use**: OpenWrt from source with a kernel slimmed for 32 MiB ("Source build") |
| `files-open-wifi/` | Wi-Fi on from the first boot, **open** (no password), SSID `OpenWrt`, on LAN: `build.sh -F hap-lite/files-open-wifi` (OpenWrt's board.json Wi-Fi defaults). Anyone in range is on your LAN: set a root password at once |
| `initramfs-packages.txt` | the much smaller set for the install image (`build.sh -i`): no LuCI, Wi-Fi, firewall, DHCP |
| `test-from-19.07.sh` | checks the upgrade from 19.07 ("Upgrade from 19.07") |
| `initramfs.py` | takes the official initramfs apart and puts a new rootfs in (`split`, `cpio`, `replace`) |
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
| `…-941-2nd-initramfs-kernel.bin` | first install: netboot from RAM (small rootfs, `-i`) |
| `…-941-2nd-squashfs-sysupgrade.bin` | flash: RouterBOOT 6.x |
| `…-941-2nd-squashfs-sysupgrade-v7.bin` | flash: RouterBOOT 7.x |

Options: `-p FILE` other package list, `-i FILE` other initramfs package
list, `-F DIR` extra files (e.g. your `etc/config`; flashed image only),
`-I` skip the initramfs, `-w DIR` / `-o DIR` work and output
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
5. The initramfs, with its own small rootfs. The ImageBuilder can't link
   a kernel, so `build.sh` starts from the official mAP lite initramfs
   (same kernel). That is `lzma-loader(lzma(vmlinux-initramfs + DTB))`,
   and vmlinux-initramfs carries the rootfs as an lzma'd cpio followed by
   its length (`__initramfs_size`). `initramfs.py` takes that apart;
   `build.sh` then
   - builds a rootfs from `initramfs-packages.txt` plus the hAP lite board
     scripts (an ImageBuilder run, root dir only),
   - packs it as OpenWrt does: cpio (newc, root:root) with the official
     `/init` and `/dev` nodes, and `lzma -lc1 -lp2 -pb2 -d20 -eos`,
   - puts it in place of the official rootfs and sets
     `__initramfs_size`; the rest of the kernel stays byte-identical,
   - appends the hAP lite DTB, compresses it (`lzma -lc1 -lp2 -pb2`) and
     builds OpenWrt's lzma-loader around it from the ImageBuilder's source,
     with the stock cross gcc.

   Both lzma steps are first checked to reproduce the official streams
   byte-for-byte.

   The official initramfs carries LuCI (uhttpd, rpcd, attended
   sysupgrade): a 12.7 MB rootfs. The new one is 4.2 MB (the image is
   4.5 MB instead of 7.1 MB). At boot, `/init` copies the rootfs into a
   fresh tmpfs before starting OpenWrt, so for a moment it sits in RAM
   twice: about 8 MB now, instead of 25 MB on a 32 MiB box.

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

## Upgrade from 19.07

Already running OpenWrt 19.07 (ar71xx) on it? Then no netboot is needed:
sysupgrade straight from 19.07.

**Use `…-941-2nd-squashfs-sysupgrade.bin`, not `-v7`.** A box running
19.07 has RouterBOOT 6.x (RouterBOOT 7 can't boot 19.07's ELF kernel),
and a v7 image wouldn't boot on it. 19.07 doesn't know about v7 images
and would flash one without complaint.

1. Check on the box:
   ```sh
   cat /tmp/sysinfo/board_name       # rb-941-2nd
   grep firmware /proc/mtd           # size 00fe0000 (firmware at 0x20000, as 25.12 expects)
   free                              # after copying the image: a few MB still free
   ```
2. Optional: keep a copy of the old settings for reference
   (`sysupgrade -b /tmp/backup-19.07.tar.gz`, then copy it off). They
   can't be carried over (step 3).
3. Copy the image to `/tmp` and flash it **with `-n`** (don't keep
   settings: 19.07's ar71xx config doesn't fit 25.12, and 19.07 doesn't
   know that):
   ```sh
   scp …-941-2nd-squashfs-sysupgrade.bin root@192.168.1.1:/tmp/
   ssh root@192.168.1.1 sysupgrade -n -v /tmp/openwrt-25.12.6-ath79-mikrotik-mikrotik_routerboard-941-2nd-squashfs-sysupgrade.bin
   ```
4. It comes back as 25.12.6 at 192.168.1.1 on ports 2-4 (port 1 is
   WAN), fresh settings, LuCI on http.

If it doesn't come back, netboot the initramfs (next section) and
sysupgrade from there, or put RouterOS back with Netinstall.

What `test-from-19.07.sh` checks (all passed for this build; run it
again after changing packages):

- 19.07.10's own `sysupgrade -T -n` (every check, no flashing), run in the
  official 19.07.10 rootfs under qemu-user as `rb-941-2nd`, accepts the
  image (our image lists `rb-941-2nd` in its supported devices). As
  controls, the 19.07 image passes and our image is refused for another
  board.
- A simulated flash: 16 MiB with 19.07 installed and its overlay full of
  data, then what 19.07's upgrade does (`mtd write - firmware`, the same
  `firmware` partition from 0x20000 in both releases). 25.12's parsers
  (`mtdsplit_minor`, `mtdsplit_squashfs`, ported to Python) find the
  YAFFS `kernel` and the squashfs, the squashfs is byte-identical, and
  the overlay starts with `deadc0de`. So 25.12 formats a fresh overlay
  (8.8 MiB) instead of mounting 19.07's.
- Not covered: booting 25.12 on the real box (no emulator for this
  board).

## Source build (32 MiB RAM)

The ImageBuilder images above use the official ath79/mikrotik kernel,
which is shared with the 64-128 MiB MikroTik boards. On the hAP lite it
leaves too little RAM: measured on the box, 25.12 had ~20.5 MiB after
boot (19.07: 26.9 MiB) and its first boot ran out of memory (LED solid, no
DHCP, no Wi-Fi; Ethernet itself worked). `source/build.sh` builds OpenWrt
v25.12.6 just for this board:

```sh
hap-lite/source/build.sh -F hap-lite/files-open-wifi -F hap-lite/files-debug-log
```

- `source/patches/0003`: the subtarget kernel without NAND/UBI/UBIFS,
  RB4xx/RB91x, DSA, PCI, BPF, zstd; 32 KiB printk buffer
- `source/config.seed`: kernel `-Os`, no kallsyms, debugfs, core dumps,
  SysRq, memory cgroups, namespaces (so no ujail); squashfs 64 KiB blocks
  and 2 cached fragments; packages as `packages-noluci.txt` (wpad-mesh-wolfssl,
  zram-swap) without PPPoE and uboot-envtools. IPv6, 802.11s mesh and
  dnsmasq stay.

Kernel RAM that is never freed (from the built `vmlinux`): 5441 KiB,
against ~10000 KiB for the official 25.12 mikrotik kernel and 5118 KiB
for 19.07. All 56 modules resolve against it (`depmod -e`). Because the
kernel is its own, kernel modules can't come from the official
repositories later (other packages can).

Flash it like any sysupgrade image, but from 19.07's rescue initramfs
stream it instead of copying it to `/tmp` (that runs a 32 MiB box out of
RAM):

```sh
cat hap-lite-25.12.6-SLIM-sysupgrade.bin | ssh root@192.168.1.1 'mtd -e firmware write - firmware && echo WRITE-OK'
```

## Debug image

For a box that boots (LED solid) but answers neither on Ethernet nor on
Wi-Fi. Build:

```sh
hap-lite/build.sh -p hap-lite/packages-noluci.txt -F hap-lite/files-open-wifi -F hap-lite/files-debug-log -F hap-lite/files-debug -I -o hap-lite/work/out-debug
```

1. Netboot the official 19.07.10 initramfs
   (`openwrt-19.07.10-ar71xx-mikrotik-rb-nor-flash-16M-initramfs-kernel.bin`,
   as in "Install", PC on port 1). It runs from RAM, hands out addresses
   on ports 2-4 and doesn't touch the flash.
2. From it, `sysupgrade -n` the debug image (19.07 accepts it:
   `test-from-19.07.sh`).
3. Wait 7 minutes. All four ports are LAN in this image: if DHCP or the
   `OpenWrt` Wi-Fi works now, ssh in and read `/root/debug/` there.
4. Otherwise, netboot the 19.07 initramfs again and read the log from
   the flash (25.12's overlay, JFFS2):
   ```sh
   grep rootfs_data /proc/mtd                 # e.g. mtd8
   mount -t jffs2 -o ro /dev/mtdblock8 /mnt
   ls /mnt/root/debug/
   ```
   and on the PC: `scp -O -r root@192.168.1.1:/mnt/root/debug .`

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
3. The initramfs comes up at 192.168.1.1 on ports **2-4** (it has the
   hAP lite's switch layout; port 1 is WAN). It runs no DHCP server, so
   keep the PC's fixed address and move the cable to port 2, 3 or 4. It has
   no firewall either: everything is open while it runs, so keep it off
   untrusted networks. Copy the image and flash it:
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
- The initramfs was checked the same way: outside its rootfs (and the
  size word) its kernel is byte-identical to the official one, its rootfs
  has `/init`, the `/dev` nodes, dropbear/scp, sysupgrade, mtd, fwtool,
  swconfig, and its board scripts give the layout above under qemu-user.
- 32 MiB RAM is tight for 25.12 (OpenWrt recommends at least 64 MiB).
  The kernel image is the official 14 MB one (the official rootfs's space
  is now mostly zeros; the kernel frees that space once it has unpacked the
  rootfs), plus the 4.2 MB rootfs twice at boot. If it still runs out of
  memory, cut `initramfs-packages.txt` further (e.g. `-urngd`). Once it's
  installed, `zram-swap` (in `packages.txt`) helps, and dropping `luci`
  frees the most.
