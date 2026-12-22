# superwrt
A lightweight container-based desktop OS built on **OpenWrt** and **LXC**. Why? OpenWrt is small enough that it can function on [a potato](https://github.com/yoonsikp/openwrt-hap-lite), while providing all the packages needed for this. Fork it, and build using Github Actions. Or download the .img in Releases.

After booting, it starts a minimal Wayland compositor (Sway) with tagged sockets (`security-context-v1`) for each container.
A secure key combo (i.e. `Ctrl+Alt+1`) will switch to the desired workspace, isolated from the others.

Includes GPU drivers for AMD and Intel (amdgpu, i915, xe) and ALSA for PulseAudio sockets.
System upgrades take less than a minute, and it's designed to be reliable (ZFS hotplug, verified root, lockdown kernel).
Minimum GPU required : Intel HD Graphics 500, AMD GCN 1.0, or better. Has a software rendering fallback.

Perfect for a mini-lab (e.g. Jellyfin) or resurrecting an old laptop as your living room PC. 

## Code Review and LLM Usage
All code outside of `./lxc/` folder has been thoroughly reviewed, tested, and is to the best of my knowledge secure.
The `./lxc/` folder is still under constant development, and does not have the same security guarantee, but is still thoroughly tested and will be reviewed as well. Feel free to replace d0 with your own! The folder mount system is still under work, so I only suggest doing mounts to containers you trust.

## Quick Build
Use the GitHub Action if you don't want to build it on your own machine (~2 hours).
```
sudo apt install curl build-essential clang flex bison g++ gawk gcc-multilib g++-multilib gettext \
git libncurses-dev libssl-dev python3-setuptools rsync swig unzip zlib1g-dev file wget zstd \
gdisk dosfstools mtools f2fs-tools cryptsetup-bin systemd-ukify systemd-boot-efi uidmap grub-efi-amd64-bin

git clone https://github.com/yoonsikp/superwrt/ && cd superwrt

# Download OpenWrt and compile
./builder/build.sh  ./builder/openwrt/

# Generate d0 rootfs, for a minified build, use MESA_LLVM=0
MESA_LLVM=1 lxc/d0/build-rootfs.sh ./d0-out

# Create final image with specified packages
./builder/image.sh -F ./boot-files -F ./d0-out/files -f ./scripts/ec25.sh ./builder/openwrt
```

## d0: the central compositor
The [`d0-service`](feed/utils/d0-service) will first start [`d0-base`](lxc/d0/), a minimal Alpine container with Sway (Wayland) and a PulseAudio proxy installed. After that, the containers from `/etc/config/d0` are started in order, each container receiving a PulseAudio socket and a Wayland socket that only displays on a specific Sway workspace. Pressing `Ctrl+Alt+<n>` switches to the `[n]`th workspace (fullscreen by default). Holding `Ctrl+Alt` will flash the current workspace number. Lastly, `Ctrl+Alt+0` always brings you to a trusted login shell. 

Create a container with the following command on the host:

```
lxc-create -P /srv/private/lxc -n desktop1 -B best -t download -- -d debian -r trixie -a amd64
```

Edit the LXC config, for example: `/srv/private/lxc/desktop1/config`:
```
# Add this mount, replacing /1/ with the desired workspace (e.g. 1 to 6)
lxc.mount.entry = /run/d0-lxc/1/slot mnt/slot none bind,create=dir 0 0

# Make sure it's bridged to the local network
lxc.net.0.link = br-lan

# For GPU acceleration add the following
lxc.cgroup2.devices.allow = c 226:128 rwm
lxc.mount.entry = /dev/dri/renderD128 dev/dri/renderD128 none bind,optional,create=file 0 0
```

Run `d0-start desktop1 --unsafe` to start it with this config (or `lxc-start -P /srv/private/lxc desktop1`). Attach to the container with `d0-attach desktop1`, and run:
```
# Wayland (mouse, keyboard, display)
export WAYLAND_DISPLAY=/mnt/slot/wayland/wayland-0

# PulseAudio (defaults to output-only)
export PULSE_SERVER=unix:/mnt/slot/pulse/native

# As a regular user (not root)
brave-browser
```
The browser should appear on the screen. See `./lxc/misc/` for more, such as disk-sharing (hotplug), unprivileged containers, and build scripts for the desktop containers (e.g. Debian 13 + Brave Browser, and Debian Sid + KDE).

Caution: editing `/etc/config/d0` can lose track of `--unsafe` containers. Stop them beforehand (e.g. `d0-stop desktop1`).

## Autostart a Graphical Session
A graphical session can start at boot inside the container, with a user-defined `systemd` service and `enable-linger`.

```
mkdir -p /home/browser/.config/systemd/user/
nano  /home/browser/.config/systemd/user/desktop-session.service
```

Create the service file:
```
[Unit]
Description=Desktop Session (Sway)

[Service]
Environment=WAYLAND_DISPLAY=/mnt/slot/wayland/wayland-0
Environment=PULSE_SERVER=unix:/mnt/slot/pulse/native
Environment=XDG_SESSION_TYPE=wayland XDG_CURRENT_DESKTOP=sway
ExecStart=/usr/bin/sway

Restart=always
RestartSec=2

[Install]
WantedBy=default.target
```

Enable the service:
```
loginctl enable-linger browser
systemctl --user daemon-reload && systemctl --user enable --now desktop-session
```

## Desktop Configuration
The configuration is read from `/etc/config/d0`; after changing it: `/etc/init.d/d0 restart`. The slots are numbered 1-6, the compositor is at 0. Any of the `allow`, `share`, `share_idmap` must be explicitly added, otherwise these are the default values.

```
config compositor '0'
	option path '/rom/usr/share/lxc-system/d0'
	option desktops '/srv/private/lxc'   # directory for containers
	option all_inputs '0'      # 1: allow USB, Bluetooth and virtual input devices
	option show_system '0'     # 1: show the system login shell after boot

config slot '2'
	option container_name ''   # the container name must not be empty
	option wayland '1'
	option audio_out '1'
	option audio_full '0'      # 1: recording (mic, monitors) too
	option disabled '0'        # 1: not started and no slot made
	list allow 'gpu'          # 1: GPU through /dev/dri/renderD128
	list allow 'fuse'         # 1: fuse through /dev/fuse
	list allow 'tun'          # 1: tunnel through /dev/tun
	list allow 'kvm'          # 1: kvm through /dev/kvm
	list allow 'none'         # disable all devices (priority)
	list share 'my_mount:/mnt/share/'   # appears as /mnt/d0/my_mount in the desktop
	list share_idmap ''        # idmapped version of above
	list ipvlan 'wlan-sta'     # an extra interface on this uplink: d0-wlan-sta in the desktop
```

The sway configuration can be changed at `/etc/d0/sway_config`.

## Bluetooth Keyboard or Mouse
[bumble-uinput](https://github.com/yoonsikp/bumble-uinput) (a separate package feed) makes a
Bluetooth LE keyboard or mouse a uinput device, on this kernel without Bluetooth; d0 takes it with
`all_inputs` set to `1`.


## Files
```
builder/build.sh  - prepare an OpenWrt tree and build it
builder/image.sh  - create bootable images with the ImageBuilder from build.sh
builder/mkdisk.sh - the disk image itself (called by image.sh)
diffconfig    - build selection, based on the official x86/64 release 
kernel-config - extra kernel build flags (e.g. no VTs, lockdown mode)
packages.txt  - packages for image.sh (on top of the target defaults)

feed/         - local package feed (d0-service, d0-base, openzfs, drm-xe, hid-multitouch-custom)
boot-files/   - files added to every image (inittab, verified boot, sysupgrade)
scripts/      - sample first-boot (uci-defaults) scripts
patches/      - kernel patches (backport disable `kmod-fb`, kernel module signing, DRM: no EBUSY for a hidden cursor plane, PARTUUID in partition events, ipvlan: the router's own addresses stay the router's)
lxc/          - secure compositor, desktop patches, and container builder
```

## TODO
- Ephemeral ZFS LXC and cloning
- ZFS Encryption / PBKDF - already works on a branch
- ZFS Root - already works on a branch
- FIDO2 Key support - already works on a branch
- tpm2-pkcs11 (SSH key for openwrt in TPM)
- More than six slots
- FUSE and tun in desktops
- Remove lxc-ls dependency
- d0-import for untrusted images
- Report LXC bugs upstream: reboot drops the rootfs mount options; config parsing creates the log file;
  `lxc-create -t local` runs `sed -i` on each `templates` path without checks (`../` edits a host file,
  a symlink copies the host file it points to into the rootfs)
- Send wlroots cursor fix upstream
- Per-host fairness on a Wi-Fi WAN: cake `autorate-ingress` (`dual-dsthost nat`) on the WAN's incoming traffic
