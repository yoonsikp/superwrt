#!/bin/sh
# An Omarchy LXC image: Arch Linux amd64 with Omarchy's packages and settings, as user user (no password),
# Hyprland nested on desktop0. Builds as root with pacstrap (Arch: arch-install-scripts; Debian, Ubuntu:
# arch-install-scripts pacman-package-manager archlinux-keyring). Writes NAME.rootfs.tar.xz and
# NAME.meta.tar.xz (default NAME omarchy). On the box: README.md (lxc-create, then the desktop's map and slot)
# Env: EXTRA_CA=FILE (trusted during the build only), MIRROR (Arch's, for the build)
set -eu
umask 022
NAME=${1:-omarchy}
MIRROR=${MIRROR:-https://geo.mirror.pkgbuild.com}
OMARCHY_KEY=40DFB630FF42BCFFB047046CF0134EE680CAC571
OMARCHY_WKD=https://openpgpkey.omarchy.org/.well-known/openpgpkey/omarchy.org/hu/scsaohmoz4qo7bwupkm398ssojww4ioz?l=pkgs
HERE=$(cd "$(dirname "$0")" && pwd)
OUT=$(pwd)
die() { echo "error: $*" >&2; exit 1; }
[ "$(id -u)" = 0 ] || die "run as root (pacstrap)"
for c in pacstrap arch-chroot pacman-key gpg gpgv curl xz; do command -v $c >/dev/null || die "$c not found"; done
WORK=$(mktemp -d)
ROOT=$WORK/rootfs
cleanup() {
	if mountpoint -q "$ROOT" 2>/dev/null; then umount -R "$ROOT" 2>/dev/null || umount -l "$ROOT"; fi
	rm -rf "$WORK"
}
trap cleanup EXIT INT TERM

# Arch's current keyring, checked against the host's
for k in /usr/share/pacman/keyrings/archlinux.gpg /usr/share/keyrings/archlinux.gpg ''; do [ -f "$k" ] && break; done
[ -n "$k" ] || die "no Arch keyring on the host"
REPO=$MIRROR/core/os/x86_64
KR=$(curl -fsSL "$REPO/" | grep -o 'archlinux-keyring-[0-9][^"]*-any\.pkg\.tar\.zst' | sort -u | tail -n 1)
[ -n "$KR" ] || die "no archlinux-keyring in $REPO"
curl -fsSL -o "$WORK/$KR" "$REPO/$KR"
curl -fsSL -o "$WORK/$KR.sig" "$REPO/$KR.sig"
if grep -q 'BEGIN PGP' "$k"; then gpg --dearmor < "$k" > "$WORK/host.gpg"; else cp "$k" "$WORK/host.gpg"; fi
gpgv --keyring "$WORK/host.gpg" "$WORK/$KR.sig" "$WORK/$KR"
mkdir -p "$WORK/kr"
tar --zstd -xf "$WORK/$KR" -C "$WORK/kr" usr/share/pacman/keyrings
G=$WORK/gnupg
pacman-key --gpgdir "$G" --init >/dev/null 2>&1
pacman-key --gpgdir "$G" --add "$WORK/kr/usr/share/pacman/keyrings/archlinux.gpg" >/dev/null 2>&1
gpg --homedir "$G" --batch --quiet --no-permission-warning --import-ownertrust "$WORK/kr/usr/share/pacman/keyrings/archlinux-trusted" 2>/dev/null
for f in $(sed 's/:.*//' "$WORK/kr/usr/share/pacman/keyrings/archlinux-trusted"); do
	pacman-key --gpgdir "$G" --lsign-key "$f" >/dev/null 2>&1
done
for f in $(cat "$WORK/kr/usr/share/pacman/keyrings/archlinux-revoked"); do
	pacman-key --gpgdir "$G" --delete "$f" >/dev/null 2>&1 || true
done
pacman-key --gpgdir "$G" --updatedb >/dev/null 2>&1

# Omarchy's key, from its Web Key Directory, only the pinned fingerprint
curl -fsSL -o "$WORK/omarchy.key" "$OMARCHY_WKD"
gpg --show-keys --with-colons "$WORK/omarchy.key" | grep -q "^fpr:::::::::$OMARCHY_KEY:" || die "Omarchy's key: not $OMARCHY_KEY"

# Arch base
cat > "$WORK/pacman.conf" <<EOF
[options]
Architecture = x86_64
SigLevel = Required DatabaseOptional
GPGDir = $G
ParallelDownloads = 8
[core]
Server = $MIRROR/\$repo/os/\$arch
[extra]
Server = $MIRROR/\$repo/os/\$arch
EOF
mkdir -p "$ROOT"
pacstrap -C "$WORK/pacman.conf" -M "$ROOT" base
mount --bind "$ROOT" "$ROOT"

# Omarchy's pacman configuration (Arch's mirror after Omarchy's for the build), its packages, the user
cat > "$ROOT/etc/pacman.conf" <<'EOF'
[options]
HoldPkg = pacman glibc
Architecture = auto
CheckSpace
ParallelDownloads = 5
DownloadUser = alpm
SigLevel = Required DatabaseOptional
LocalFileSigLevel = Optional
[omarchy]
Server = https://pkgs.omarchy.org/stable/$arch
[core]
Include = /etc/pacman.d/mirrorlist
[extra]
Include = /etc/pacman.d/mirrorlist
[multilib]
Include = /etc/pacman.d/mirrorlist
EOF
printf 'Server = https://stable-mirror.omarchy.org/$repo/os/$arch\nServer = %s/$repo/os/$arch\n' "$MIRROR" > "$ROOT/etc/pacman.d/mirrorlist"
cp "$WORK/omarchy.key" "$ROOT/root/omarchy.key"
if [ -n "${EXTRA_CA:-}" ]; then cp "$EXTRA_CA" "$ROOT/etc/ca-certificates/trust-source/anchors/zz-build.crt"; fi
cat > "$ROOT/root/build.sh" <<'EOF'
set -e
update-ca-trust
pacman-key --init
pacman-key --populate archlinux
pacman-key --add /root/omarchy.key
pacman-key --lsign-key 40DFB630FF42BCFFB047046CF0134EE680CAC571
pacman -Syu --noconfirm omarchy-keyring omarchy-settings omarchy-nvim omarchy fakeroot pacman-contrib
pacman -S --needed --noconfirm --ask 4 $(OMARCHY_PATH=/usr/share/omarchy omarchy-pkg-defaults x86)

install -d /var/lib/omarchy/image
printf 'format=1\nplatform=x86\n' > /var/lib/omarchy/image/target
useradd -m -G wheel -s /bin/bash user
passwd -d user
echo '%wheel ALL=(ALL:ALL) ALL' > /etc/sudoers.d/00-omarchy-wheel
chmod 440 /etc/sudoers.d/00-omarchy-wheel

export OMARCHY_INSTALL_USER=user OMARCHY_FIRST_INSTALL=1 OMARCHY_UPGRADE=0
export OMARCHY_PATH=/usr/share/omarchy OMARCHY_INSTALL=/usr/share/omarchy/install
export OMARCHY_INSTALL_LOG_FILE=/var/log/omarchy-install.log PATH=/usr/share/omarchy/bin:$PATH
. "$OMARCHY_INSTALL/helpers/logging.sh"
for s in config/pacman-keyring config/theme-system config/browser-policy config/increase-lockout-limit \
	config/lockscreen-pam config/ssh-command-path config/ssh-keepalive config/locale config/language \
	config/region config/enable-services post-install/pacman; do
	run_logged "$OMARCHY_INSTALL/$s.sh"
done
install -Dm644 "$OMARCHY_PATH/default/udev/shure-mv7plus.rules" /etc/udev/rules.d/62-shure-mv7plus.rules
runuser -u user -- env -i HOME=/home/user USER=user LOGNAME=user PATH=/usr/local/bin:/usr/bin LANG=en_US.UTF-8 \
	OMARCHY_PATH=$OMARCHY_PATH OMARCHY_INSTALL=$OMARCHY_INSTALL ${https_proxy:+https_proxy=$https_proxy} \
	/usr/bin/omarchy-provision-user --force --first-install
rm -f /home/user/.local/state/omarchy/toggles/hypr/no-animations.lua /home/user/.local/state/omarchy/toggles/hypr/window-opaque.lua

systemctl disable linux-modules-cleanup.service power-profiles-daemon.service omarchy-shutdown-ramfs.timer
systemctl mask systemd-firstboot.service
systemctl enable pacman-init.service
EOF
cat > "$ROOT/etc/systemd/system/pacman-init.service" <<'EOF'
[Unit]
Description=Pacman keyring of this machine
ConditionPathExists=!/etc/pacman.d/gnupg/trustdb.gpg
After=time-sync.target

[Service]
Type=oneshot
ExecStart=/usr/bin/pacman-key --init
ExecStart=/usr/bin/pacman-key --populate

[Install]
WantedBy=multi-user.target
EOF
arch-chroot "$ROOT" bash /root/build.sh

# The session: Hyprland nested on desktop0 through the slot, sound through the slot's PulseAudio
U=$ROOT/home/user/.config
mkdir -p "$U/environment.d" "$U/systemd/user/default.target.wants"
printf 'PULSE_SERVER=unix:/mnt/slot/pulse/native\nXDG_SESSION_TYPE=wayland\n' > "$U/environment.d/50-slot.conf"
cat > "$U/systemd/user/omarchy-session.service" <<'EOF'
[Unit]
Description=Omarchy (Hyprland) on desktop0 (slot /mnt/slot)

[Service]
Environment=WAYLAND_DISPLAY=/mnt/slot/wayland/wayland-0
ExecStart=/usr/bin/start-hyprland
Restart=always
RestartSec=2

[Install]
WantedBy=default.target
EOF
ln -s ../omarchy-session.service "$U/systemd/user/default.target.wants/omarchy-session.service"
ln -s /dev/null "$U/systemd/user/pipewire-pulse.service"
ln -s /dev/null "$U/systemd/user/pipewire-pulse.socket"
chown -hR 1000:1000 "$ROOT/home/user/.config"
mkdir -p "$ROOT/var/lib/systemd/linger"
touch "$ROOT/var/lib/systemd/linger/user"

# What the build leaves behind
rm -rf "$ROOT/etc/pacman.d/gnupg" "$ROOT/var/lib/omarchy/image" "$ROOT/root/build.sh" "$ROOT/root/omarchy.key" \
	"$ROOT/etc/ca-certificates/trust-source/anchors/zz-build.crt"
arch-chroot "$ROOT" update-ca-trust
find "$ROOT/var/cache/pacman/pkg" -mindepth 1 -delete
: > "$ROOT/etc/machine-id"
echo LXC_NAME > "$ROOT/etc/hostname"
printf '127.0.0.1\tlocalhost\n127.0.1.1\tLXC_NAME\n::1\tlocalhost ip6-localhost ip6-loopback\n' > "$ROOT/etc/hosts"
umount "$ROOT"
tar -C "$ROOT" --numeric-owner --xattrs --xattrs-include='security.capability' -c . | xz -T0 > "$OUT/$NAME.rootfs.tar.xz"

META=$WORK/meta
mkdir -p "$META"
printf 'etc/hostname\netc/hosts\n' > "$META/templates"
echo './dev/*' > "$META/excludes-user"
cp "$HERE/desktop.conf" "$META/config"
{ cat "$HERE/desktop.conf"; echo 'lxc.include = LXC_TEMPLATE_CONFIG/userns.conf'; } > "$META/config-user"
tar -cJf "$OUT/$NAME.meta.tar.xz" -C "$META" config config-user templates excludes-user
