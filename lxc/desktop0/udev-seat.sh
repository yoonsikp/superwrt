#!/bin/bash
# Fake udev database for libinput/logind in a container without udevd.
# Tags input devices and DRM cards for seat0, classified from their /sys
# capabilities (same rules as udev's input_id).
#
# Default: only built-in devices, on buses that can't be hot-plugged
# (PS/2, I2C, SPI, RMI, ACPI/platform, sensor hubs). USB, Bluetooth and
# virtual devices are left out, so a plugged-in or injected device is not
# used by the session. Virtual devices (uinput, uhid) are rejected by their
# /sys path, since they can claim any bus type.
#
#   udev-seat.sh       built-in input devices only
#   udev-seat.sh -a    all input devices
set -u

ALL=0; [ "${1:-}" = -a ] && ALL=1
SYS=${SYS:-/sys}
DB=/run/udev/data TAGS=/run/udev/tags
if [ $ALL = 1 ]; then echo "mode   all input devices (-a)"
else echo "mode   built-in input devices only"; fi

# linux/input.h BUS_*: ISA I8042 I2C HOST SPI RMI INTEL_ISHTP AMD_SFH
BUILTIN=" 0010 0011 0018 0019 001c 001d 001f 0020 "

# Start clean, so devices left out now aren't still tagged from before
rm -f "$DB"/c13:* "$DB"/c226:* "$TAGS"/*/c13:* "$TAGS"/*/c226:*
mkdir -p "$DB" "$TAGS"/seat "$TAGS"/master-of-seat "$TAGS"/uaccess
# Explicit modes: readable by the compositor's user (libinput reads the
# database as that user), whatever umask this runs under (LuCI's rpcd: 077)
chmod 755 "${DB%/*}" "$DB" "$TAGS" "$TAGS"/seat "$TAGS"/master-of-seat "$TAGS"/uaccess

# /sys input bitmaps are hex words, highest first, one per C "long" of the
# reading process: 64-bit on x86_64, 32-bit for a 32-bit userland
# (drivers/input/input.c, input_bits_to_string). Match this shell's.
W=$(getconf LONG_BIT 2>/dev/null || echo 64)

# bit "<bitmap>" N: is bit N set?
bit() {
	local -a w=($1); local i=$(( $2 / W ))
	(( i < ${#w[@]} )) && (( (16#${w[${#w[@]}-1-i]} >> ($2 % W)) & 1 ))
}

# anykey "<key bitmap>": any key below BTN_MISC (bits 0-255)?
anykey() {
	local -a w=($1); local i n=${#w[@]}
	for (( i = n - 1; i >= 0 && i >= n - 256 / W; i-- )); do
		[ "${w[i]}" != 0 ] && return 0
	done
	return 1
}

# entry ID "tag tag" PROP=value...  -> /run/udev/data/ID + tag files
entry() {
	local id=$1 tags=$2; shift 2
	{
		echo "I:1"
		printf 'E:%s\n' "$@"
		for t in $tags; do echo "G:$t"; echo "Q:$t"; done
	} > "$DB/$id"
	chmod 644 "$DB/$id"
	for t in $tags; do : > "$TAGS/$t/$id"; chmod 644 "$TAGS/$t/$id"; done
}

for ev in "$SYS"/class/input/event*; do
	d=$ev/device c=$ev/device/capabilities
	name=$(cat "$d/name") bus=$(cat "$d/id/bustype")
	evb=$(cat "$c/ev") key=$(cat "$c/key") abs=$(cat "$c/abs") rel=$(cat "$c/rel")
	prop=$(cat "$d/properties" 2>/dev/null || echo 0)

	if [ $ALL = 0 ]; then
		if [[ $(readlink -f "$ev") == */devices/virtual/* ]]; then
			echo "skip   $name (virtual)"; continue
		elif [[ $BUILTIN != *" $bus "* ]]; then
			echo "skip   $name (bus $bus)"; continue
		fi
	fi

	types=()
	if bit "$evb" 3 && bit "$abs" 0; then                              # EV_ABS, ABS_X
		if bit "$key" 320 || bit "$key" 331; then types+=(TABLET)      # BTN_TOOL_PEN, BTN_STYLUS
		elif bit "$prop" 1; then types+=(TOUCHSCREEN)                  # INPUT_PROP_DIRECT
		elif bit "$key" 325; then types+=(TOUCHPAD)                    # BTN_TOOL_FINGER
		elif bit "$key" 330; then types+=(TOUCHSCREEN)                 # BTN_TOUCH only
		elif bit "$key" 272; then types+=(MOUSE)                       # BTN_LEFT: VM abs mouse
		elif bit "$key" 288 || bit "$key" 304; then types+=(JOYSTICK)  # BTN_JOYSTICK/GAMEPAD
		fi
	fi
	if bit "$rel" 0 && bit "$rel" 1 && bit "$key" 272; then             # REL_X/Y, BTN_LEFT
		types+=(MOUSE)
		bit "$prop" 5 && types+=(POINTINGSTICK)                         # INPUT_PROP_POINTING_STICK
	fi
	if bit "$key" 30 && bit "$key" 16; then types+=(KEY KEYBOARD) # KEY_A, KEY_Q
	elif anykey "$key"; then types+=(KEY)                         # e.g. power button
	fi

	if [ ${#types[@]} = 0 ]; then
		echo "skip   $name (not a keyboard/pointer)"; continue
	fi
	entry "c$(cat "$ev/dev")" "seat" ID_INPUT=1 ID_SEAT=seat0 \
		$(printf 'ID_INPUT_%s=1 ' "${types[@]}")
	echo "input  $name -> ${types[*]}"
done

# simpledrm (the firmware framebuffer, kernel-config) is replaced when the
# boot GPU's driver loads. If it's still there next to another card (a boot
# GPU without a driver, e.g. NVIDIA, plus a working iGPU), it goes on a seat
# of its own: wlroots counts a card without ID_SEAT as seat0 and would render
# on the boot GPU's simpledrm, in software
simpledrm() { [ "$(basename "$(readlink -f "$1/device/driver")")" = simple-framebuffer ]; }
other_gpu=0
for card in "$SYS"/class/drm/card[0-9]*; do
	[[ $(basename "$card") =~ ^card[0-9]+$ ]] && [ -e "$card/dev" ] || continue
	simpledrm "$card" || other_gpu=1
done

for card in "$SYS"/class/drm/card[0-9]*; do
	# cardN only; skip connectors like card0-HDMI-A-1
	[[ $(basename "$card") =~ ^card[0-9]+$ ]] && [ -e "$card/dev" ] || continue
	if simpledrm "$card" && [ $other_gpu = 1 ]; then
		entry "c$(cat "$card/dev")" "" ID_SEAT=seat-simpledrm
		echo "skip   $(basename "$card") (simpledrm, another GPU is there)"
		continue
	fi
	# ID_FOR_SEAT is "drm-" + udev's path tag "<bus>-<device>", e.g.
	# pci-0000_00_02_0 or platform-fde60000_gpu (non [A-Za-z0-9-] -> _).
	# Only used for multi-seat; left out if the GPU has no bus (virtual).
	dev=$(readlink -f "$card/device")
	bus=$(basename "$(readlink -f "$dev/subsystem" 2>/dev/null)")
	props=(ID_SEAT=seat0)
	if [ -n "$bus" ] && [ -e "$card/device" ]; then
		tag=$(echo "$bus-$(basename "$dev")" | sed 's/[^A-Za-z0-9-]\{1,\}/_/g; s/^_//; s/_$//')
		props+=(ID_FOR_SEAT=drm-$tag)
	fi
	entry "c$(cat "$card/dev")" "seat master-of-seat uaccess" "${props[@]}"
	echo "drm    $(basename "$card") (${tag:-no bus})"
	unset tag
done
