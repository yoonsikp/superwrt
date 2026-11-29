#!/usr/bin/env bash
# OpenWrt v25.12.6 from source for the hAP lite (RB941-2nD) only, with a
# kernel slimmed for its 32 MiB RAM (hap-lite/README.md "Source build").
#
# Usage: hap-lite/source/build.sh [-j N] [-F DIR]... [openwrt-dir]
#   openwrt-dir  where to clone/build (default: hap-lite/work/openwrt-src)
#   -j N         parallel jobs (default: nproc + 1)
#   -F DIR       files for the image (OpenWrt's files/); repeatable.
#                Default: hap-lite/files-open-wifi
#
# Steps: clone v25.12.6, git am hap-lite/patches/0001-0002 (the device,
# MAC fallback) and hap-lite/source/patches/0003 (slim kernel), feeds,
# config.seed, files/, make. Images in <openwrt-dir>/bin/targets/ath79/mikrotik/.
# The first run builds the toolchain: an hour or more.
#
# Host: OpenWrt's build prerequisites (Debian/Ubuntu: build-essential gawk
# gettext libncurses-dev libssl-dev python3 python3-setuptools rsync swig
# unzip wget zlib1g-dev file). Root works (FORCE_UNSAFE_CONFIGURE=1 is set).
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
HAP=$(dirname "$HERE")
JOBS=$(( $(nproc) + 1 ))
FILES_DIRS=()
while getopts "j:F:h" opt; do
	case $opt in
		j) JOBS=$OPTARG ;;
		F) FILES_DIRS+=("$(cd "$OPTARG" && pwd)") ;;
		*) sed -n '2,19s/^# \{0,1\}//p' "$0"; exit 1 ;;
	esac
done
shift $((OPTIND - 1))
TREE=${1:-$HAP/work/openwrt-src}
[[ ${#FILES_DIRS[@]} -gt 0 ]] || FILES_DIRS=("$HAP/files-open-wifi")
export FORCE_UNSAFE_CONFIGURE=1

if [[ ! -d $TREE/.git ]]; then
	git clone --depth 1 --branch v25.12.6 https://github.com/openwrt/openwrt.git "$TREE"
	git -C "$TREE" -c user.name=hap-lite -c user.email=hap-lite@localhost am \
		"$HAP"/patches/0001-*.patch "$HAP"/patches/0002-*.patch "$HERE"/patches/0003-*.patch
fi
cd "$TREE"
[[ -d feeds/packages ]] || { ./scripts/feeds update -a && ./scripts/feeds install -a; }
cp "$HERE/config.seed" .config
make defconfig
rm -rf files
mkdir files
for d in "${FILES_DIRS[@]}"; do cp -a "$d"/. files/; done
make -j"$JOBS" download
make -j"$JOBS"
ls -l bin/targets/ath79/mikrotik/*941-2nd*
