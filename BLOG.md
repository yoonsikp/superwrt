# OpenWrt 25.12 on a MikroTik hAP lite (RB941-2nD)

The hAP lite is a cheap 2.4 GHz MikroTik router: QCA9533 SoC, **32 MiB
RAM**, 16 MiB SPI NOR flash, four 100 Mbit ports. OpenWrt supported it up
to 19.07 (the old ar71xx target, `rb-941-2nd`). When ar71xx was dropped,
the board was never ported to ath79, so OpenWrt 25.12 has no image for it.

This post shows how to build one: OpenWrt 25.12.6 from source, three
small patches, and a kernel slimmed down until 25.12 fits in 32 MiB. The
result runs as a mesh node with 802.11s mesh, WPA3, IPv6, LuCI, dnsmasq
and the firewall, with about 8 MiB of RAM available while idle.

Everything referenced here is in the `hap-lite/` folder of this repository.

## 1. What was missing, and the two problems

**Device support.** The hAP lite uses the same SoC, kernel and flash
layout as boards ath79 does support (mAP lite, hEX lite). Only its
description was missing. The hardware facts come from 19.07's ar71xx code
(`mach-rbspi.c`, `rbhapl_setup`):

- all four ports on the built-in switch, behind GMAC1. Port 1 (internet)
  is PHY3, ports 2-4 are PHY2-PHY0. GMAC0 is not wired.
- Wi-Fi is the SoC's ath9k, with calibration in RouterBOOT's `hard_config`
  at 0x1000 and the MAC at base + 4
- user LED on GPIO14 (active low), reset button on GPIO16

**RAM.** The first images used the official ImageBuilder and the
official ath79/mikrotik kernel. They booted, the LED went solid, and then
there was nothing: no DHCP, no Wi-Fi. Measured on the box, that kernel
left about 20.5 MiB, against 26.9 MiB on 19.07. The first boot ran out of
memory, and the OOM killer took dnsmasq and hostapd. That kernel is shared
with MikroTik boards that have 64-128 MiB (NAND, UBI, DSA and so on), so a
board-specific source build is the fix.

| Permanent kernel RAM | KiB |
|---|---|
| official 25.12 ath79/mikrotik kernel | ≈ 10000 |
| this build | **5087** |
| OpenWrt 19.07 (ar71xx) | 5118 |

## 2. What you need

- a Linux x86-64 build machine with about 15 GB of free disk. The first
  build takes 1-2 hours (toolchain).
- OpenWrt's build prerequisites, on Debian/Ubuntu:

  ```sh
  sudo apt install build-essential gawk gettext libncurses-dev libssl-dev \
    python3 python3-setuptools rsync swig unzip wget zlib1g-dev file git
  ```

- this repository:

  ```sh
  git clone https://github.com/yoonsikp/superwrt.git
  cd superwrt
  git checkout claude/busy-planck-8i54cv
  ```

The pieces:

| File | What it does |
|---|---|
| `hap-lite/patches/0001-*.patch` | adds the device: device tree, image definition, switch layout, Wi-Fi calibration |
| `hap-lite/patches/0002-*.patch` | MAC fallback: no broken `:` MAC on LAN/WAN if `hard_config` can't be read |
| `hap-lite/source/patches/0003-*.patch` | slim kernel for this board only: no NAND/UBI/UBIFS, RB4xx/RB91x, DSA, PCI, BPF, zstd; 32 KiB printk buffer |
| `hap-lite/source/config.seed` | the build configuration (section 4) |
| `hap-lite/files-open-wifi/` | first-boot default: Wi-Fi on, open, SSID `OpenWrt` |
| `hap-lite/files-no-console/` | `/etc/inittab` without the serial console login |
| `hap-lite/source/build.sh` | does all of section 3 in one go |

## 3. Download, patch, build

The short way:

```sh
hap-lite/source/build.sh -F hap-lite/files-open-wifi -F hap-lite/files-no-console
```

The same steps by hand:

```sh
# 1. OpenWrt 25.12.6
git clone --depth 1 --branch v25.12.6 https://github.com/openwrt/openwrt.git openwrt
cd openwrt

# 2. the patches
git am ../hap-lite/patches/0001-*.patch ../hap-lite/patches/0002-*.patch \
       ../hap-lite/source/patches/0003-*.patch

# 3. package feeds
./scripts/feeds update -a
./scripts/feeds install -a

# 4. configuration
cp ../hap-lite/source/config.seed .config
make defconfig

# 5. first-boot files (optional)
mkdir -p files
cp -a ../hap-lite/files-open-wifi/. ../hap-lite/files-no-console/. files/

# 6. build (FORCE_UNSAFE_CONFIGURE=1 only if you build as root)
make -j"$(nproc)" download
make -j"$(nproc)"
```

The images land in `bin/targets/ath79/mikrotik/`:

| Image | Use |
|---|---|
| `…-941-2nd-squashfs-sysupgrade.bin` | flash it on **RouterBOOT 6.x** |
| `…-941-2nd-squashfs-sysupgrade-v7.bin` | flash it on **RouterBOOT 7.x** |
| `…-941-2nd-initramfs-kernel.bin` | netboot from RAM |

## 4. What the configuration changes

From `config.seed`, applied on top of the target defaults:

- **Kernel:** compiled for size (`-Os`); no kallsyms, debug info,
  debugfs, core dumps or SysRq; no memory cgroups and no namespaces;
  **no printk** (no `dmesg`, which saves about 350 KiB but also means no
  trace of OOM kills or driver errors)
- **squashfs:** 64 KiB blocks and 2 cached fragments, instead of 256 KiB
  × 3
- **packages:**
  - `wpad-mesh-mbedtls`: 802.11s mesh, WPA3, 802.11r/k/v, sharing the TLS
    library that apk already uses
  - `luci-light`: LuCI without the package manager page and without HTTPS
  - `zram-swap`: compressed swap in RAM, which matters a lot here
  - removed: PPPoE, `procd-ujail` (needs namespaces), `uboot-envtools`,
    ntpd
- **kept:** IPv6 (odhcpd, odhcp6c), dnsmasq, firewall4

Change it to suit you. Two things to watch out for:

- `PACKAGE_MAC80211_DEBUGFS` turns the kernel's debugfs back on
- `luci-light` pulls in firewall4 through `luci-app-firewall`

Kernel modules have to come from **your** build. Official `kmod-*`
packages don't fit this kernel. Other packages install from openwrt.org
as usual (section 6).

## 5. Install

**Coming from OpenWrt 19.07** (ar71xx, board `rb-941-2nd`): sysupgrade
straight from 19.07 with the **non-v7** image. A box running 19.07 has
RouterBOOT 6, and 19.07 doesn't know v7 images, so it would flash the
wrong one without complaint. Use `-n`, because the ar71xx settings don't
carry over:

```sh
scp -O openwrt-*-941-2nd-squashfs-sysupgrade.bin root@192.168.1.1:/tmp/
ssh root@192.168.1.1 sysupgrade -n /tmp/openwrt-*-941-2nd-squashfs-sysupgrade.bin
```

`hap-lite/test-from-19.07.sh IMAGE` checks this path before you flash.
It runs 19.07's own `sysupgrade -T` under qemu-user and simulates the
flash write.

**Coming from RouterOS**, or recovering a box that doesn't come up:
netboot something into RAM, then write the image from there.

- RouterBOOT netboots over **port 1** via BOOTP/TFTP. Hold reset at
  power-on until the LED goes off. The server can be `dnsmasq
  --bootp-dynamic --enable-tftp` on the PC, with the PC at 192.168.1.10.
  On macOS, switch Wi-Fi off during the netboot, or the BOOTP replies
  leave through the wrong interface.
- On 32 MiB, don't `scp` the image into the RAM system's `/tmp`: that runs
  it out of memory. Stream it straight onto the flash instead:

  ```sh
  cat openwrt-*-941-2nd-squashfs-sysupgrade.bin | ssh root@192.168.1.1 'mtd -e firmware write - firmware && echo WRITE-OK'
  ```

  Then check the result with `head -c <image size> /dev/mtdN | sha256sum`
  (`N` from `grep firmware /proc/mtd`) and reboot. The official 19.07.10
  initramfs (`ar71xx/mikrotik`, `rb-nor-flash-16M-initramfs-kernel.bin`)
  is a reliable rescue system for this.

**Later updates on 25.12:** sysupgrade as usual (the `-v7` image if your
RouterBOOT is 7.x; 25.12's sysupgrade checks that and refuses the wrong
one). Free memory first, because the image is copied to `/tmp`:

```sh
wifi down; /etc/init.d/dnsmasq stop; /etc/init.d/odhcpd stop; /etc/init.d/rpcd stop; /etc/init.d/uhttpd stop
```

## 6. After the first boot

- **Set a root password straight away** (`passwd`). The default Wi-Fi is
  open.
- LuCI is at `http://192.168.1.1`. It is the biggest RAM user while you
  use it (about 1.5-2.5 MiB idle, more on the Wi-Fi pages). You can run it
  on demand: `/etc/init.d/rpcd disable; /etc/init.d/uhttpd disable`, then
  `start` both when you need them.
- To stop uhttpd from trying to create an HTTPS certificate on every
  start (no HTTPS support is installed):

  ```sh
  uci delete uhttpd.main.listen_https; uci set uhttpd.main.redirect_https='0'; uci commit uhttpd
  ```

- A smaller log buffer: `uci set system.@system[0].log_size='16'; uci commit system`
- **Installing packages:** a plain `apk update && apk add …` loads all
  ~10,000 package entries into RAM and can crash the box. Use one
  repository and no cache:

  ```sh
  apk add --no-cache --repositories-file /dev/null \
    -X https://downloads.openwrt.org/releases/25.12.6/packages/mips_24kc/base/packages.adb PACKAGE
  ```

- Without ntpd there's no battery clock, so set the time by hand before
  HTTPS downloads if it has drifted far (`date -s …`).

## 7. As a mesh node

An access point and an 802.11s mesh interface, both in the `lan` bridge,
plus a matching mesh on the main router. Clients then get their addresses
from the main router through the mesh. If you disable the hAP lite's own
DHCP server, do it properly:

```sh
uci set dhcp.@dnsmasq[0].disabled='1'; uci commit dhcp; /etc/init.d/dnsmasq stop
```

(`/etc/init.d/dnsmasq disable` alone isn't enough: interface triggers
restart it.) Also, **don't cable port 1 (WAN) into the same router the
mesh goes to.** The box then sits in the same network twice, once bridged
and once routed, and DHCP on the LAN ports stops working reliably.

## 8. Lessons learned

- **The symptom of too little RAM:** LED solid, no DHCP, no Wi-Fi.
  Ethernet itself still works, so `ssh` into a RAM-booted image with a
  fixed IP shows it.
- Compare `free` and `dmesg | grep Memory:` between the old and the new
  system: the kernel's size is the number that matters.
- Most of the gain came from five things: `-Os`, no kallsyms, no BPF, no
  zstd, and a small printk buffer. On this board the printk buffer was
  575 KiB, because of the metadata per message slot. Everything else is
  tens of KiB.
- `top` shows VSZ, not RAM. Use `RssAnon` and `VmSwap` from
  `/proc/<pid>/status` to see what a process really costs. ntpd, for
  example, was 50 KiB.
- zram is a net gain: what's swapped out takes about a third of the space.
