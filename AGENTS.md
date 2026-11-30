# Notes for agents working on superwrt

## A sensible default the first time, the user's choice after that

When superwrt creates something the user can change afterwards, it sets a
sensible default only when the thing is new, and keeps whatever is there
from then on. Routine work (an upgrade, a boot script) must not quietly
undo a choice the user made.

Example, the UEFI boot entry `openwrt-uki` (`efi_ensure_bootentry`,
`files/lib/upgrade/dm-verity-helper.sh`):

- **missing** (a fresh install, a new disk, cleared NVRAM): create it first
  in `BootOrder`. The user has just installed superwrt and expects it to
  boot (and some firmwares' own disk entries replace the UKI's command
  line).
- **stale** (after every upgrade: p1 gets a new GUID with every build):
  remake it under the same number, in the same place in `BootOrder`. The
  user may have put another system, a stick or network boot first; making
  the entry the default again would override that on every upgrade.
- **current**: leave it alone.
