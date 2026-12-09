# superwrt
A lightweight container-based desktop OS built on **OpenWrt** and **LXC**. Why? OpenWrt is small enough that it can function on [a potato](https://github.com/yoonsikp/openwrt-hap-lite), while providing the packages needed for this. Fork it, and build using Github Actions. Or download the .img in Releases.

After booting, it starts a minimal Wayland compositor (Sway) with tagged sockets (`security-context-v1`) for each container.
A secure key combo (i.e. `Ctrl+Alt+1`) will switch to the desired workspace, isolated from the others.

Includes GPU drivers for AMD and Intel (video transcoding support) and ALSA for PulseAudio sockets.
System upgrades take less than a minute, and it's designed to be reliable (ZFS hotplug, verified root, lockdown kernel).
Minimum GPU required : Intel HD Graphics 500, AMD GCN 1.0, or better. Has a software rendering fallback.

Perfect for a mini-lab or resurrecting an old laptop as your living room PC.

## Code Review and LLM Usage
All code outside of `./lxc/` folder has been thoroughly reviewed, tested, and is to the best of my knowledge secure.
The`./lxc/` folder is still under constant development, and does not have the same security guarantee, but is still thoroughly tested and will be reviewed as well. Feel free to replace desktop0 with your own!

## Quick Build
Use the GitHub Action if you don't want to build it on your own machine (~2 hours).
```
sudo apt install build-essential clang flex bison g++ gawk gcc-multilib g++-multilib gettext \
git libncurses-dev libssl-dev python3-setuptools rsync swig unzip zlib1g-dev file wget zstd \
gdisk dosfstools mtools f2fs-tools cryptsetup-bin systemd-ukify systemd-boot-efi uidmap grub-efi-amd64-bin

git clone https://github.com/yoonsikp/superwrt/ && cd superwrt

# Download OpenWrt and compile
./builder/build.sh  ./builder/openwrt/

# Generate desktop0 rootfs, for a minified build, use MESA_LLVM=0
MESA_LLVM=1 lxc/desktop0/build-rootfs.sh ./desktop0-out

# Create final image with specified packages
./builder/image.sh -F ./files-boot -F ./files-desktop -F ./desktop0-out -f ./firstboot/ec25.sh ./builder/openwrt
```

## desktop0: the central compositor
The `desktop` service will first start `desktop0`, the compositor service, and then start containers named `desktop[1-6]` from `/srv/lxc`. `desktop0` is quite simply, an Alpine container with just a few programs installed (Sway, foot, and a PulseAudio mixer). Each desktop container receives a tagged Wayland and PulseAudio socket, and can only output to a single sway workspace - fullscreen for direct GPU scanout. Pressing `Ctrl+Alt+<n>` switches to the `[n]`th workspace. Holding `Ctrl+Alt` will flash the current desktop number. Lastly, press `Ctrl+Alt+0` for a login shell.

Create a container, either from the Luci-LXC Page, or with the following command on the host:

```
lxc-create -n desktop1 -B best -t download -- -d debian -r trixie -a amd64
```

Edit the LXC config, for example desktop1 (`/srv/lxc/desktop1/config`):
```
# Add this mount, replacing /1/ with the desired workspace (e.g. 1 to 6)
lxc.mount.entry = /run/desktop-lxc/1/share mnt/slot none bind,create=dir 0 0
# Devices the host gives this desktop (none yet), same number
lxc.mount.entry = /run/desktop-lxc/1/dev mnt/dev none bind,ro,create=dir 0 0

# Make sure it's bridged to the local network
lxc.net.0.link = br-lan

# For GPU acceleration add the following
lxc.cgroup2.devices.allow = c 226:128 rwm
lxc.mount.entry = /dev/dri/renderD128 dev/dri/renderD128 none bind,optional,create=file 0 0
```

Run `/etc/init.d/desktop restart` to load the new config. Attach to the container with `lxc-attach desktop1`, and run:
```
# Wayland (mouse, keyboard, display)
export WAYLAND_DISPLAY=/mnt/slot/wayland/wayland-0

# PulseAudio (defaults to output-only)
export PULSE_SERVER=unix:/mnt/slot/pulse/native

# As a regular user (not root)
brave-browser
```
The browser should appear on the screen. See `./lxc/misc/` for more, such as disk-sharing (hotplug), unprivileged containers, and build scripts for the desktop containers (e.g. Debian 13 + Brave Browser, and Debian Sid + KDE).

## Autostart a graphical session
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
The configuration is read from `/etc/config/desktop`. You can disable autostart, disable insecure inputs (i.e. USB mouse, keyboard, etc.), and enable `full_audio '1'` for mic/monitor access.
```
# Desktop settings, after changing: /etc/init.d/desktop restart

config desktop 'desktop0'
	# Input devices desktop0's sway uses (/usr/libexec/desktop0-devices):
	#   0  built-in only (PS/2, I2C, SPI, ACPI/platform...)
	#   1  all: also USB, Bluetooth and virtual devices (uinput/uhid)
	# Enumerates when desktop0 starts; so no hotplug.
	option all_input '1'

# Desktops (desktop1 ... desktop6) start at boot if they exist;
# config desktop 'desktop1'
#	option autostart '0'
#	option full_audio '1'
```

The sway configuration can be changed at `/etc/sway/config`.


## Files
```
builder/build.sh  - prepare an OpenWrt tree and build it
builder/image.sh  - create bootable images with the ImageBuilder from build.sh
builder/mkdisk.sh - the disk image itself (called by image.sh)
diffconfig    - build selection, based on the official x86/64 release 
kernel-config - extra kernel build flags (e.g. no VTs, lockdown mode)
packages.txt  - packages for image.sh (on top of the target defaults)

feed/         - local package feed (backport hid-multitouch-custom, openzfs, zram-ecc)
files-boot/   - files added to every image (inittab, verified boot, sysupgrade)
files-desktop/ - files for the optional compositor (desktop0, desktops, PulseAudio, backlight)
firstboot/    - sample first-boot (uci-defaults) scripts
patches/      - kernel patches (backport disable `kmod-fb`, kernel module signing, DRM: no EBUSY for a hidden cursor plane, PARTUUID in partition events)
lxc/          - secure compositor, desktop patches, and container builder
```

## TODO
- Ephemeral ZFS LXC starts
- ZFS LXC cloning
- ZFS Encryption / PBKDF
- ZFS Root?
- FIDO2 Key support
- tpm2-pkcs11 (SSH key for openwrt in TPM)


