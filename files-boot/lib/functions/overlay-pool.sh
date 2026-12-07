# overlay-pool.sh (README "RAM layout"): what can be done with an overlay pool once one is chosen
# (overlay-menu prints its GUID). Not used by preinit yet: a library to try out by hand,
#   . /lib/functions/overlay-pool.sh
# Pools are named by GUID and opened only from the partitions given (never a copy elsewhere);
# nothing is written until op_import_rw. Datasets: POOL/overlay/build-<12 hex> (build_dataset).

# op_devs GUID: the partitions whose newest good ZFS label belongs to that pool (as overlay-menu)
op_devs() {
	local p d
	for p in /sys/class/block/*/partition; do
		[ -e "$p" ] || continue; p=${p%/partition}; d=${p##*/}
		[ "$(zdb -l "/dev/$d" 2>/dev/null | sed -n 's/^    pool_guid: //p' | head -n1)" = "$1" ] && echo "$d"
	done
}

# op_lock: one user of this library at a time (the menu, or by hand): fails if another holds it
op_lock() { exec 9>/tmp/overlay-pool.lock && flock -n 9 || { echo "overlay-pool: in use (/tmp/overlay-pool.lock)" >&2; return 1; }; }

# op_import GUID ro|rw: imports that pool from its own partitions only, not mounted (-N), no
# cachefile, under a temporary name op-GUID (-t: not written to the disks; every overlay pool is
# named openwrt-overlay, and nothing else knows this one); ro writes nothing to the disks. Prints
# the name. A pool imported already (the running overlay) is used as it is, under its own name
op_import() {
	local d o= ro= n
	n=$(zpool list -H -o name,guid 2>/dev/null | awk -v g="$1" '$2 == g { print $1 }')
	[ -z "$n" ] || { echo "$n"; return 0; }
	for d in $(op_devs "$1"); do o="$o -d /dev/$d"; done
	[ -n "$o" ] || { echo "no partitions of pool $1" >&2; return 1; }
	[ "$2" = ro ] && ro="-o readonly=on"
	zpool import -N -f -o cachefile=none $ro $o -t "$1" "op-$1" >&2 && echo "op-$1"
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
# (kept, so FROM stays bootable; op_destroy TO undoes it) and a clone of it. Copy-on-write:
# instant, no space until either changes. Unlike sysupgrade, everything comes along (installed
# packages, changed files), which can break on another build
op_carry() {
	local s="$1/overlay/$2@carry-$3"
	op_has_build "$1" "$3" && { echo "$1/overlay/$3 exists already" >&2; return 1; }
	zfs snapshot "$s" && zfs clone -o mountpoint=legacy "$s" "$1/overlay/$3"
}

# op_is_clone POOL BUILD: that build's dataset is a clone (op_carry); its origin is printed
op_is_clone() {
	local o; o=$(zfs get -H -o value origin "$1/overlay/$2" 2>/dev/null) && [ -n "$o" ] && [ "$o" != - ] && echo "$o"
}

# op_destroy POOL BUILD: removes that build's dataset. A clone takes its origin snapshot along
# (unless another clone still uses it). Refused: the mounted overlay, and a dataset whose own
# snapshots have clones (op_promote one of those first)
op_destroy() {
	local d="$1/overlay/$2" o s
	zfs list "$d" >/dev/null 2>&1 || { echo "$d: no such dataset" >&2; return 1; }
	grep -q "^$d /overlay " /proc/mounts && { echo "$d: the running overlay" >&2; return 1; }
	for s in $(zfs list -H -o name -t snapshot "$d" 2>/dev/null); do
		[ "$(zfs get -H -o value clones "$s")" = - ] ||
			{ echo "$d: $s has clones ($(zfs get -H -o value clones "$s")): op_promote first" >&2; return 1; }
	done
	o=$(op_is_clone "$1" "$2")
	zfs destroy -r "$d" || return 1
	[ -z "$o" ] || [ "$(zfs get -H -o value clones "$o" 2>/dev/null)" != - ] || zfs destroy "$o"
}

# op_promote POOL BUILD: a clone stops depending on its origin (zfs promote: the snapshot moves to
# it), so the build it came from can be destroyed
op_promote() { op_is_clone "$1" "$2" >/dev/null || { echo "$1/overlay/$2: not a clone" >&2; return 1; }
	zfs promote "$1/overlay/$2"; }

# op_prune POOL [KEEP]: destroys all but the newest KEEP (default 2) builds; skips the running
# overlay and builds that others depend on (op_destroy refuses them)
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
	zpool attach -f "$1" "$m" "/dev/$2"
}

# op_warn_carry FROM TO: what carrying an overlay across builds means, before the choice
op_warn_carry() {
	cat >&2 <<EOF
!! This pool has no settings for this build ($2); the newest are $1's.
!! Carrying copies $1's WHOLE overlay (not only the settings, as sysupgrade does):
!! packages installed there and files changed there come along and may break on this build.
!! An older build than $1 is riskier still. $1 itself is kept, and so is a snapshot:
!! undo with op_destroy, or boot $1's build again.
EOF
}
