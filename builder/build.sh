#!/bin/sh
# superwrt OpenWrt build (README "Build"): the pinned release + patches/ + feed/ + kernel-config + diffconfig
# Usage: ./builder/build.sh [-u] [openwrt-dir]; -u updates the official feeds; another release: TAG=v25.12.7 ./builder/build.sh
set -eu
trap 'exit 130' INT TERM   # Ctrl+C stops the script, not just the current make
UPDATE=0; [ "${1:-}" = -u ] && { UPDATE=1; shift; }
HERE=$(cd "$(dirname "$0")/.." && pwd); TAG=${TAG:-v25.12.6}; TREE=${1:-$HERE/builder/openwrt}

[ -d "$TREE/.git" ] || git clone https://git.openwrt.org/openwrt/openwrt.git "$TREE"
cd "$TREE"
git fetch -q origin tag "$TAG" 2>/dev/null || true
git checkout -q "$TAG"   # refuses if the tree has changes and TAG is another commit

for p in "$HERE"/patches/*.patch; do   # skip patches already applied
	git apply -R --check "$p" 2>/dev/null || git apply "$p"
done

{ cat feeds.conf.default; echo "src-link custom $HERE/feed"; } > feeds.conf
[ -d feeds ] && [ $UPDATE = 0 ] || ./scripts/feeds update -a   # official feeds: first run, or with -u
./scripts/feeds update custom && ./scripts/feeds install -a

mkdir -p env   # extra kernel symbols, merged after OpenWrt's; copied only when changed (no kernel reconfigure)
cmp -s "$HERE/kernel-config" env/kernel-config || cp "$HERE/kernel-config" env/kernel-config
cp "$HERE/diffconfig" .config && make defconfig
make download -j"$(getconf _NPROCESSORS_ONLN)"
make -j"$(getconf _NPROCESSORS_ONLN)" IGNORE_ERRORS=m || make -j1 V=s IGNORE_ERRORS=m   # failed: again, one job, to show the error
rm -f build_dir/target-*/linux-*/linux-*/scripts/sign-file-openssl   # patches/0002 builds it to sign the kmods
echo "images: $TREE/bin/targets/x86/64/"
