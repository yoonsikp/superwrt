# When a pool's disk goes away: what happens, what to do

A pool on removable storage (an SD card, a USB disk) will see its disk
vanish: pulled, knocked loose, or a slot that drops the card by itself.
This page goes through each case: what you notice, what the box does on its
own, and what's left to you. How the pieces work is in [README.md](README.md)
("Pulled disks").

> **Status:** OpenZFS 2.4.5. Patches 102 and 103 and the current hotplug
> scripts are checked against its source and tested in a BusyBox shell with
> stand-ins for `zpool` (its JSON output) and `blkid`, not yet on hardware. See [Checking it on the box](#checking-it-on-the-box).

## At a glance

| What happened | What you notice | What the box does | Your part |
|---|---|---|---|
| Card pulled while something writes, put back | everything on the pool freezes, then carries on | resumes the pool 2 s after it's back | nothing |
| Card pulled while idle, put back | nothing, then errors in `zpool status` | reopens the pool's disk 2 s after it's back | look at `zpool status -v`, then `zpool clear` |
| Card drops out and back several times (loose contact) | short freezes | one action, 2 s after the last return | check the card (scrub) |
| Card pulled and never put back | everything on the pool stays frozen | nothing (it waits) | `reboot -f` |
| All disks of a multi-disk pool gone, some back | the pool stays frozen or degraded | waits until all are back, logs how many are | wait, or carry on by hand |
| Disk imported and written on another machine, put back | the pool doesn't come back | refuses the disk, logs it | decide after a reboot |
| Box boots | — | nothing extra | — |
| A USB stick without ZFS plugged in | — | nothing | — |

## The pieces

| Piece | Job |
|---|---|
| `failmode=wait` (pool property) | while a pool can't write, it waits instead of failing: programs freeze, nothing is lost or half-written |
| `20-by-partuuid` (hotplug) | keeps `/dev/disk/by-partuuid/<PARTUUID>` pointing at each partition, so a disk is found again under a new name (`sdb` → `sdc`); remembers which disks went away |
| `90-zfs-resume` (hotplug) | when a pool's disk is back: brings the pool back (`zpool clear` or `zpool reopen`) |
| patch 101 | `zpool clear` on a suspended pool reopens its disks (else it would retry on the dead device) |
| patch 102 | `zpool clear` while the disk is still missing fails at once (else it hangs forever) |
| patch 103 | a disk written by another machine meanwhile isn't taken back (else two histories mix on it) |

## One disk (the SD card)

### Pulled while something writes, then put back

```
card out ──► writes can't land ──► pool SUSPENDED, everything on it freezes
card in  ──► 2 s quiet ──► zpool clear ──► pool ONLINE, frozen programs carry on
```

- Nothing is lost: the writes waited in memory.
- Log: `pool card resumed (mmcblk1p1, PARTUUID …, back)`

### Pulled while idle, then put back

ZFS doesn't notice a disk that's gone while nothing is read or written. A
pulled disk returns "no such device" errors, and only plain I/O errors make
ZFS check, so the pool stays `ONLINE` on a device that no longer exists, and
errors pile up while it says `ONLINE`.

```
card out ──► pool still "ONLINE" on the dead device (errors count up)
card in  ──► 2 s quiet ──► zpool reopen -n ──► pool on the card again
```

- Log: `pool card: reopened its disks (…); check zpool status -v card for errors`
- Then: `zpool status -v card` (any damaged files listed?), and
  `zpool clear card` once you've looked, to reset the error counters.

### The card keeps dropping out (loose contact, worn card)

Each return restarts a 2-second timer; the pool is only touched 2 s after
the card has stopped coming and going. A removal within those 2 s cancels
it. One action, however much it flaps.

If the card dropped out by itself (no hand on it), check it once it's back:
`zpool scrub card`.

### Pulled and not put back

Everything on the pool stays frozen: programs, `ls /srv/lxc`, desktops that
live there. That's `failmode=wait` protecting the data.

- `zpool clear card` now fails at once ("no such device or address") rather
  than hanging (patch 102).
- To get the box back without the card: `reboot -f`. A normal reboot hangs
  trying to stop what's frozen. Don't run `sync` first: it hangs on the
  pool too.
- After the reboot, with the card in: `zpool import card` (if it wasn't
  imported at boot), `zpool status -v card`, `zpool scrub card`. Only the
  last few seconds of writes before the pull can be missing.

### "`zpool status` hangs"

With a pool suspended, `zpool status` can wait forever, and while it waits
it holds a lock that makes later `zpool` commands wait too. Ways around it:

| To see | Hang-free command |
|---|---|
| a pool's state (`ONLINE`, `SUSPENDED`, …) | `cat /proc/spl/kstat/zfs/card/state` |
| what the box did, and why | `logread \| grep zfs` |
| what's stuck | `for f in /proc/[0-9]*/stat; do read -r l < "$f" && set -- $l && [ "$3" = D ] && echo "$1 $2"; done` |

`ps` can hang too (it reads the command line of stuck processes).
Processes stuck in state `D` can't be killed; a resume or a reboot frees
them.

## Several disks (mirrors, raidz)

A pool may only carry on with disks that have everything it wrote.
Otherwise it continues from a stale base, and the disks still out hold
another history; ZFS never merges two histories, one of them would be lost.

The box looks at each **group** of the pool (each mirror, raidz or single
disk; special and dedup groups too; cache, spares and logs don't count).
Every group must have either all its disks back (together they hold
everything: whatever the pool wrote landed on at least one of them), or,
while the pool is `ONLINE`, enough **complete** disks to hold all its data:
one for a mirror, all but one for a raidz1, all but two for a raidz2. The
disks that come back are then resilvered from those. A suspended pool
waits for all disks of every group that lost any. If one group is short,
it waits, and says which:
`pool tank: sdb1 is back; waiting for the rest of mirror-0 (1 of 2 disks present); …`

A disk counts as **complete** only if both sides agree:

| Check | From | Rules out |
|---|---|---|
| it never went away | the box's own record of removals | a disk that was pulled and came back (it missed what was written meanwhile) |
| ZFS says `ONLINE` | `zpool status -j` | a disk ZFS has faulted, removed or taken offline |
| no write errors | `zpool status -j` | a disk that is there but failing: each write error is a write it missed |
| not being resilvered, not waiting for one | `zpool status -j` | a new or returning disk that is still being filled |

Being present proves nothing by itself: a failing card or a hung USB
bridge can stay present while every write to it fails.

Write errors count since the last `zpool clear`. A disk with old errors
isn't counted as complete until you've looked (`zpool status -v`) and
cleared them; until then the box waits where it would otherwise carry on
from that disk.

| Pool | Sequence | What the box does |
|---|---|---|
| 2-way mirror | 2 → 1 | nothing (runs degraded, normal ZFS) |
| | 2 → 1 → 2 | reopens; the returning disk is resilvered from the one that stayed |
| | 2 → 0 → 1 | waits: `waiting for the rest of mirror-0 (1 of 2 disks present)` |
| | 2 → 0 → 2 | resumes / reopens with both |
| 3-way mirror | 3 → 2, 3 → 1 | nothing (degraded) |
| | 3 → 1 → 2 → 3 | reopens each time; resilvered from the live ones |
| | 3 → 0 → 1 → 2 | waits (1 of 3, 2 of 3) |
| | 3 → 0 → … → 3 | resumes / reopens with all three |
| | `c` out, `b` out and back, `a` with write errors | waits for `c`: `a` isn't complete |
| raidz1 of 3 | 3 → 2 → 3 | reopens (all back) |
| | 3 → 1 → 2 | waits: one surviving raidz disk isn't a full copy |
| | 3 → 1 → 2 → 3 | reopens with all |
| raidz2 of 4 | 4 → 2 → 3 | reopens: the two that stayed hold everything |
| 2 mirrors striped (mirror-0, mirror-1) | a disk of mirror-0 out and back | reopens; resilvered from its partner |
| | one disk of each out, one back | reopens: each mirror still has a disk that stayed |
| | mirror-0 fully out, one of its disks back | waits for mirror-0's other disk, although mirror-1 is fine: neither of mirror-0's disks has everything |
| mirror + a single disk | the single disk out, a mirror disk out and back | waits for the single disk: it's its group's only copy |
| any | the special mirror fully out, one back | waits (special holds metadata: as needed as the data) |
| any | another disk pulled while one's return is being handled | checks again right before acting: `changed meanwhile, not touched`, and waits |
| any | a cache, spare or log device missing | doesn't count; acts on the data disks |

**When it waits and a disk won't come back** (dead for good): carry on
without it by hand, knowing the pool continues from the disks that are
there:

```sh
zpool clear tank          # a suspended pool
zpool reopen tank         # an ONLINE one
```

Then `zpool replace tank <dead disk> <new disk>` when you have a
replacement.

A single-disk pool never waits this way: its one disk is all of its disks.

### Pulled again while resilvering

A disk that comes back is brought up to date (resilvered) from the others.
If a disk is pulled before that finishes, nothing is lost. Each disk has
its own list of what it's missing, and ZFS only empties that list once a
resilver has finished while the disk was there for all of it.

Example: a 2-way mirror; `a` stayed, `b` came back and is resilvering from `a`.

**The resilvering disk (`b`) is pulled again**

```
a ██████████ complete
b ████░░░░░░ 40% … pulled
```

- `a` has everything; the pool carries on, degraded.
- The resilver ends "with errors", and `b` is still marked as missing data.
- `b` back → the box reopens (`a` never left) → ZFS starts a new resilver
  for `b`. If another is still running, it restarts (under 10% done) or
  follows it.
- Cost: the new resilver copies `b`'s missing data from the start again.
  Time, not data.
- If `b` was the new disk of a `zpool replace`, the replace stays open, and
  the old disk is only detached after a complete resilver.

**The only complete disk (`a`) is pulled**

```
a ██████████ complete … pulled
b ████░░░░░░ 40%
```

- `b` serves what it already has and takes new writes; the pool usually
  stays up, degraded.
- Reading a block `b` doesn't have yet fails. Programs get I/O errors, and
  `zpool status -v` lists "permanent errors", which last only while `a` is
  out. If one of those blocks is the pool's own metadata, the pool
  suspends: everything freezes until `a` is back.
- `a` back → the box reopens (or resumes, if it suspended) → one resilver
  fixes both ways: `a` gets the new writes, `b` the rest of the old data.
  The pool never forked, so nothing conflicts.
- Then `zpool scrub` to clear the error list.

**The half-resilvered `b` doesn't count as complete** (it is still being
filled), so the box never carries on from `b` alone. Here it doesn't need
to: once `a` is back, every disk of the group is present again, and
together they hold everything.

## A disk that visited another machine

The dangerous case: the pool is still imported here (frozen or idle), its
disk is taken out, used on another machine, and put back. That machine
wrote into space this pool thinks is free, may have reused blocks this pool
still points to, and wrote its own pointers with the same numbers this pool
will use. Taking the disk back would mix two histories on one disk.

| On the other machine | Result |
|---|---|
| `zpool import card` | refused there: "last accessed by another system" (superwrt's `/etc/hostid` is random from first boot) |
| `zpool import -o readonly=on card` | fine: nothing is written, the disk comes back unchanged |
| `zpool import -f card`, used, put back | **refused here** (patch 103): kernel log `pool 'card': … was written by another system (label hostid …, txg …; this pool is at txg …): not reopened`. The pool stays as it was. |

**After a refused disk, the box reboots** (`reboot -f`, the pool was
frozen). At boot:

| How the other machine left the disk | At boot here | You get |
|---|---|---|
| exported (`zpool export card`) | imported normally | the other machine's state |
| pulled while imported | refused: "last accessed by another system" | `zpool import -f card` gives the other machine's state |

Either way the pool is consistent: this pool's history up to the pull,
then the other machine's changes. Lost: only what this box still held in
memory when the disk was pulled.

**Two boxes with the same `/etc/hostid`** (one flashed from a backup of the
other) are the one gap: to ZFS they're the same machine, so neither the
import check nor patch 103's hostid check tells them apart. Patch 103's
second check (the disk must not be ahead of this pool, one transaction
group of slack) still catches most cases; it can miss a session of a few
seconds whose card was pulled without exporting. Damage then: the other
box's few seconds are lost, and until this box has written past them a
reboot may need `zpool import -F` (rewinds to this box's state, intact).
Avoid it: after cloning an install, delete `/etc/hostid` on the copy; its
first boot makes a new one.

**Best practice either way:** `zpool export card` before taking the disk
elsewhere (needs the pool healthy), or import read-only there.

## Boot and everyday events

- **Booting:** every disk is "added" again at boot. That isn't a return:
  no disk went away, so no pool is touched.
- **A pool's disk plugged in after boot** (a pool that isn't imported):
  not imported automatically, only at boot. By hand:
  `zpool import -d /dev/disk/by-partuuid <pool>`, or
  `/etc/init.d/zfs restart` (imports and mounts what `/etc/config/zfs`
  lists).
- **A disk added to a pool after boot as `/dev/sdX`** (`zpool attach`,
  `add`, `replace`): ZFS knows it by that name, which can point at another
  device after a re-plug. The box leaves that pool alone and logs
  `… also has disks by other names (…): not touched`. Fix: `zpool export
  <pool> && zpool import -d /dev/disk/by-partuuid <pool>`, or reboot.
- **Partition table re-reads, other USB sticks, SD cards without ZFS:**
  ignored.
- **A disk of a pool with the same name but another pool** (an old card
  also called `card`): left alone, logged:
  `… carries a label for pool card, but not the imported one (GUID …): left alone`.
- **Hotplug never waits on a disk:** OpenWrt handles device events one at
  a time for the whole system (USB, network, buttons). The scripts do
  their disk reads and `zpool` commands in the background, so a card that
  stops answering can't hold up anything else.

## What ZFS's status means here

- **`ONLINE` doesn't mean healthy.** It means the disk could be opened the
  last time ZFS checked. Error counts never change a disk's state by
  themselves; that rule ("10 errors in 10 minutes: faulted") lives in
  ZED, ZFS's event daemon, which this package doesn't run. Read the READ,
  WRITE and CKSUM columns: anything but 0 means something happened since
  the last `zpool clear`.
- **`SUSPENDED`** (shown at the pool level): writes are waiting for the
  disk. Everything using the pool is frozen.
- **`zpool clear`** resets the error counters and resumes a suspended pool.
  On an `ONLINE` pool it doesn't replace a dead device, and it erases the
  evidence; look at `zpool status -v` first.
- **`zpool reopen`** closes and reopens a pool's disks; it doesn't resume a
  suspended pool. `-n` keeps a running scrub going.

## Commands you'll want

| For | Command |
|---|---|
| pool state, never hangs | `cat /proc/spl/kstat/zfs/<pool>/state` |
| what the box did | `logread \| grep zfs` |
| errors and damaged files | `zpool status -v <pool>` |
| check every block | `zpool scrub <pool>` |
| reset the error counters (after looking) | `zpool clear <pool>` |
| before taking a disk out | `zpool export <pool>` |
| using the disk on another machine safely | `zpool import -o readonly=on <pool>` |
| errors instead of freezing (not for desktops' data) | `zpool set failmode=continue <pool>` |
| out of a frozen pool | `reboot -f` (no `sync`) |
| a pool that won't import after a mess | `zpool import -F <pool>` (rewinds a few transaction groups; loses the newest) |

## Limits

- **A pool holding the root filesystem** can't be rescued by any of this:
  with it frozen, `hotplug-call`, `sh`, `blkid` and `zpool` can't be loaded
  from it. Not a superwrt setup (its root is the verified erofs image); a
  root pool belongs on disks that don't drop out, mirrored.
- **Two machines with the same `/etc/hostid`:** see above.
- **No warning when a disk leaves an idle pool:** it still says `ONLINE`
  until it's back (and reopened) or something reads it.
- **A failed resume isn't retried** until the disk's next return; it's
  logged.
- **A dead disk in a pool that went fully down:** never resumed
  automatically; your call.

## Checking it on the box

After a build with patches 102 and 103 and the current scripts:

| Test | Expected |
|---|---|
| card out while writing, `zpool clear card` | fails at once ("no such device or address"), no hang |
| card out while writing, back in | `logread`: `pool card resumed`; state `ONLINE` |
| card out while idle, back in | `logread`: `reopened its disks` |
| plain reboot | no `resumed` / `reopened` line |
| card imported with `-f` on another machine, written, exported, back in | kernel log: `was written by another system`; pool unchanged |
