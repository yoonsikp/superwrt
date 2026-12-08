# overlay-pool.sh (README "RAM layout"): what can be done with an overlay pool once one is chosen
# (overlay-menu prints its GUID). Not used by preinit yet: a library to try out by hand,
#   . /lib/functions/overlay-pool.sh
# Pools are named by GUID and opened only from the partitions given (never a copy elsewhere);
# nothing is written until op_import_rw. Datasets: POOL/overlay/build-<12 hex> (build_dataset).

# op_label DEV: "name poolguid memberguid leaves top children txg" from DEV's newest ZFS label copy with
# a good checksum (zdb -l reads all 4, userspace); nothing if none. leaves: the member GUIDs of its
# top-level vdev (e.g. both halves of its mirror, comma-separated), top: that vdev's number,
# children: how many top-level vdevs the pool has, txg: when that label was written (between members,
# ZFS trusts the highest). Only [A-Za-z0-9._:-] of what the disk says
op_label() {
	zdb -l "/dev/$1" 2>&1 | awk '
		function c(x) { gsub(/[^A-Za-z0-9._:,-]/, "", x); x = substr(x, 1, 400); return x == "" ? "-" : x }
		/^LABEL [0-9]/ { i++; bad[i] = /Bad label cksum/; tree = 0 }
		/^    name: / { name[i] = $2 } /^    txg: / { txg[i] = $2 } /^    pool_guid: / { pg[i] = $2 }
		/^    guid: / { g[i] = $2 } /^    vdev_children: / { nch[i] = $2 }
		/^    [a-z]/ { tree = /^    vdev_tree:/; next }
		tree { match($0, /^ +/); k = RLENGTH
			if ($1 == "type:") ty[k] = $2
			if (k == 8 && $1 == "id:") top[i] = $2
			if ($1 == "guid:" && ty[k] ~ /disk|file/) lv[i] = lv[i] (lv[i] == "" ? "" : ",") $2 }
		END { for (j = 1; j <= i; j++) if (!bad[j] && (b == "" || txg[j] + 0 > txg[b] + 0)) b = j
			if (b != "") print c(name[b]), c(pg[b]), c(g[b]), c(lv[b]), c(top[b]), c(nch[b]), c(txg[b]) }'
}

# op_devs GUID: the partitions of that pool (op_label). Fails, printing nothing, when two of them
# hold the same member (a copy: which one is can't be told), so such a pool is never imported
op_devs() {
	local p d l out=
	for p in /sys/class/block/*/partition; do
		[ -e "$p" ] || continue; p=${p%/partition}; d=${p##*/}
		l=$(op_label "$d"); [ "$(echo "$l" | cut -d' ' -f2)" = "$1" ] && out="$out$d $(echo "$l" | cut -d' ' -f3)
"
	done
	[ -z "$(printf %s "$out" | awk '{ print $2 }' | sort | uniq -d)" ] ||
		{ echo "pool $1: ZFS member collision: unplug one" >&2; return 1; }
	printf %s "$out" | awk '{ print $1 }'
}

# op_link DEV: DEV's /dev/disk/by-partuuid link, else /dev/DEV: pools record the paths they're
# imported or attached by, and zfs-resume expects these. Made here first: preinit has no hotplug,
# so a disk plugged in while the menu is open has none yet
op_link() {
	local u; HOTPLUG_TYPE= ACTION=add DEVTYPE=partition DEVNAME=$1 sh /etc/hotplug.d/block/20-by-partuuid >/dev/null
	u=$(blkid -s PARTUUID -o value "/dev/$1" 2>/dev/null | tr A-F a-f)
	[ -n "$u" ] && [ -e "/dev/disk/by-partuuid/$u" ] && echo "/dev/disk/by-partuuid/$u" || echo "/dev/$1"
}

# op_pools [NAME]: "GUID name" of each pool on the partitions (op_label), only those named NAME if given
op_pools() {
	local p
	for p in /sys/class/block/*/partition; do [ -e "$p" ] && { p=${p%/partition}; op_label "${p##*/}"; }; done |
		awk -v n="$1" '$2 != "" && (n == "" || $1 == n) && !seen[$2]++ { print $2, $1 }'
}

# op_create DEV: a new overlay pool, openwrt-overlay, on DEV (whatever labels it had cleared first).
# Prints its name
op_create() {
	zpool labelclear -f "$(op_link "$1")" 2>/dev/null
	zpool create -f -o ashift=12 -o failmode=wait -o cachefile=none -o compatibility=openzfs-2.4 \
		-O compression=lz4 -O atime=off -O canmount=off openwrt-overlay "$(op_link "$1")" >&2 && echo openwrt-overlay
}

# op_dir: /tmp/overlay-pool, made by root for root only (nothing in it can be planted); fails otherwise
op_dir() {
	mkdir -m 700 /tmp/overlay-pool 2>/dev/null
	[ -n "$(ls -ldn /tmp/overlay-pool | awk '$1 == "drwx------" && $3 == 0')" ] ||
		{ echo "overlay-pool: /tmp/overlay-pool isn't root's own directory" >&2; return 1; }
}

# op_lock: one user of this library at a time (the menu, or by hand): fails if another holds it
op_lock() { op_dir && { exec 9<>/tmp/overlay-pool/lock && flock -n 9 || { echo "overlay-pool: in use (/tmp/overlay-pool/lock)" >&2; return 1; }; }; }

# op_import GUID ro|rw [keep]: imports that pool from its own partitions only (their by-partuuid
# links), not mounted (-N), no cachefile; never with a member collision (op_devs). Under a temporary
# name op-GUID (-t: not written to the disks; every overlay pool is named openwrt-overlay, and nothing
# else knows this one), or with keep under its own (preinit: the overlay to run on). ro writes
# nothing to the disks. Prints the name. A pool imported already is used as it is, under its own name
op_import() {
	local d o= ro= n
	n=$(zpool list -H -o name,guid 2>/dev/null | awk -v g="$1" '$2 == g { print $1 }')
	[ -z "$n" ] || { echo "$n"; return 0; }
	d=$(op_devs "$1") || return 1   # never with a member collision
	for d in $d; do o="$o -d $(op_link "$d")"; done
	[ -n "$o" ] || { echo "no partitions of pool $1" >&2; return 1; }
	[ "$2" = ro ] && ro="-o readonly=on"
	if [ "$3" = keep ]; then
		zpool import -N -f -o cachefile=none $ro $o "$1" >&2 &&
			zpool list -H -o name,guid | awk -v g="$1" '$2 == g { print $1 }'
	else
		zpool import -N -f -o cachefile=none $ro $o -t "$1" "op-$1" >&2 && echo "op-$1"
	fi
}

# op_export POOL
op_export() { zpool export "$1"; }

# op_close POOL: exports it if op_import imported it (a temporary op- name), else leaves it
op_close() { case $1 in op-[0-9]*) op_export "$1" ;; esac; }

# op_reopen GUID POOL ro|rw: the pool again, read-only or read-write (a pool of ours is exported
# and imported again; one imported already stays as it is). Prints its name
op_reopen() { op_close "$2" && op_import "$1" "$3"; }

# op_free POOL: bytes free for the overlay
op_free() { zfs get -Hp -o value available "$1/overlay"; }

# op_resilver POOL: how far a resilver (after op_join) has got, e.g. "380 MiB resilvered, 37% done";
# nothing when none runs. From zpool status's JSON (scan_stats; as zpool prints it: issued out of
# to_examine less skipped). It only moves while the pool is imported read-write
op_resilver() {
	zpool status -jp --json-int "$1" 2>/dev/null | jq -r '.pools[].scan_stats // empty
		| select(.function == "RESILVER" and .state == "SCANNING")
		| "\(.processed / 1048576 | floor) MiB resilvered, \(.issued * 100 / ([.to_examine - .skipped, 1] | max) | floor)% done"'
}

# op_blank DEV: DEV holds no ZFS label (it may be joined)
op_blank() { ! zdb -l "/dev/$1" 2>/dev/null | grep -q '^    pool_guid: '; }

# op_builds POOL: its build datasets, oldest first (createtxg: in the pool's own order, not a clock)
op_builds() {
	zfs list -H -p -o createtxg,name -d 1 "$1/overlay" 2>/dev/null | sort -n |
		awk '$2 ~ /\/build-[0-9a-f]+$/ { print $2 }'
}

# op_newest POOL: its newest build dataset
op_newest() { op_builds "$1" | tail -n1; }

# op_has_build POOL BUILD: that build (build-<hash>) has its dataset
op_has_build() { zfs list "$1/overlay/$2" >/dev/null 2>&1; }

# op_carry POOL FROM TO: TO (build-<hash>) gets a copy of FROM's whole overlay: a snapshot of FROM
# (FROM@carry-TO, FROM's until FROM is destroyed) and a clone of it. Nothing else moves. The
# snapshot only lives while both builds do (op_destroy). Copy-on-write: instant, no space until
# either changes. Unlike sysupgrade, everything comes along (installed packages, changed files),
# which can break on another build
op_carry() {
	local s="$1/overlay/$2@carry-$3"
	op_has_build "$1" "$3" && { echo "$1/overlay/$3 exists already" >&2; return 1; }
	zfs snapshot "$s" && zfs clone -o mountpoint=legacy "$s" "$1/overlay/$3"
}

# op_snap POOL BUILD: a snapshot of that build as it is now (BUILD@keep); fails if it has one. It
# stays on that build and goes with it (not carry-...: those can move to another build)
op_snap() { zfs snapshot "$1/overlay/$2@keep"; }

# op_sweep POOL: destroys every carry snapshot (BUILD@carry-...) nothing is cloned from any more,
# on all builds: whatever left it (a destroyed build, a power cut half-way, an older version)
op_sweep() {
	local s
	for s in $(zfs list -H -o name -t snapshot -r "$1/overlay" 2>/dev/null | grep '/overlay/build-[^/@]*@carry-'); do
		[ "$(zfs get -H -o value clones "$s")" != - ] || zfs destroy "$s"
	done
}

# op_destroy POOL BUILD: removes that build's dataset; builds can be destroyed in any order.
# 1. Its snapshots nothing was cloned from go first (its @keep): a promote would take them along.
# 2. If builds were cloned from it, the one cloned from the newest such snapshot is promoted: zfs
#    promote hands over that snapshot and all older ones, here only shared ones, so the others
#    then hang off the promoted build.
# 3. The build itself, then op_sweep: no carry leaves anything behind.
# Refused: the mounted overlay
op_destroy() {
	local d="$1/overlay/$2" s
	zfs list "$d" >/dev/null 2>&1 || { echo "$d: no such dataset" >&2; return 1; }
	grep -q "^$d /overlay " /proc/mounts && { echo "$d: the running overlay" >&2; return 1; }
	for s in $(zfs list -H -o name -t snapshot -d 1 "$d" 2>/dev/null); do
		[ "$(zfs get -H -o value clones "$s")" != - ] || zfs destroy "$s" || return 1
	done
	s=$(zfs list -H -o name -t snapshot -S createtxg -d 1 "$d" 2>/dev/null | head -n 1)
	[ -z "$s" ] || zfs promote "$(zfs get -H -o value clones "$s" | cut -d, -f1)" || return 1
	zfs destroy "$d" || return 1
	op_sweep "$1"
}

# op_prune POOL [KEEP]: destroys all but the newest KEEP (default 2) builds; skips the running
# overlay (op_destroy refuses it)
op_prune() {
	local d n; n=$(op_builds "$1" | wc -l)
	for d in $(op_builds "$1" | head -n $((n > ${2:-2} ? n - ${2:-2} : 0))); do
		op_destroy "$1" "${d##*/}" && echo "destroyed $d" >&2
	done; return 0
}

# op_join POOL DEV: DEV (e.g. sda2) becomes a mirror half of the pool's first member; resilvers.
# DEV is overwritten: the caller makes sure it's ours and blank
op_join() {
	local m; m=$(zpool status -P "$1" | awk '$1 ~ /^\/dev\// { print $1; exit }') && [ -n "$m" ] || return 1
	zpool attach -f "$1" "$m" "$(op_link "$2")"
}

# op_warn_carry FROM TO: what carrying an overlay across builds means, before the choice. Only
# letters, digits, spaces and - _ : / here: the menu shows nothing else of an op_ message
op_warn_carry() {
	cat >&2 <<EOF
Carrying $1 to $2:
- the WHOLE overlay of $1 is copied - not only the settings as sysupgrade does
- packages installed there and files changed there come along and may break on this build
- the older the build carried the riskier
- $1 is kept and still boots with its own build
- the two share their data until one of them is destroyed
- to undo: import the pool and destroy $2
EOF
}
