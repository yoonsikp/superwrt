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

# op_import GUID ro|rw: imports that pool from its own partitions only, not mounted (-N), no
# cachefile; ro writes nothing to the disks. Prints the pool's name
op_import() {
	local d o= ro=
	for d in $(op_devs "$1"); do o="$o -d /dev/$d"; done
	[ -n "$o" ] || { echo "no partitions of pool $1" >&2; return 1; }
	[ "$2" = ro ] && ro="-o readonly=on"
	zpool import -N -f -o cachefile=none $ro $o "$1" >&2 || return 1
	zpool list -H -o name,guid | awk -v g="$1" '$2 == g { print $1 }'
}

# op_export POOL
op_export() { zpool export "$1"; }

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
# (kept, so FROM stays bootable and the copy can be undone) and a clone of it. Copy-on-write:
# instant, no space until either changes. Unlike sysupgrade, everything comes along (installed
# packages, changed files), which can break on another build
op_carry() {
	local s="$1/overlay/$2@carry-$3"
	op_has_build "$1" "$3" && { echo "$1/overlay/$3 exists already" >&2; return 1; }
	zfs snapshot "$s" && zfs clone -o mountpoint=legacy "$s" "$1/overlay/$3"
}

# op_uncarry POOL TO: undoes op_carry (the clone, then its snapshot)
op_uncarry() {
	local o; o=$(zfs get -H -o value origin "$1/overlay/$2") && [ "$o" != - ] || return 1
	zfs destroy "$1/overlay/$2" && zfs destroy "$o"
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
!! undo with op_uncarry, or boot $1's build again.
EOF
}
