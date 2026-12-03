#!/usr/bin/env bash
set -euo pipefail

# Boot real iOS (Apple T8030 / iPhone 11) via ChefKiss Inferno QEMU with VNC output.
# Tuned for Galaxy A05 (4 GB RAM -> default IOS_RAM=2G; override with IOS_RAM=4G on PC).
# Connect VNC viewer (AVNC / RealVNC) to 127.0.0.1:5900.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
WORK="${1:-$PWD/ios14-work}"
QEMU_BIN="${QEMU_BIN:-$SCRIPT_DIR/bin/qemu-system-aarch64}"
export LD_LIBRARY_PATH="$SCRIPT_DIR/lib:${LD_LIBRARY_PATH:-}"

IOS_RAM="${IOS_RAM:-2G}"
IOS_SMP="${IOS_SMP:-4}"
VNC_DISPLAY="${VNC_DISPLAY:-127.0.0.1:0}"

KERNEL="${KERNEL:-$WORK/extracted/kernelcache.release.iphone12b}"
DTB="${DTB:-$WORK/extracted/Firmware/all_flash/DeviceTree.n104ap.im4p}"
TRUSTCACHE="${TRUSTCACHE:-$(find "$WORK" -maxdepth 3 -name '*trustcache*' | head -n 1)}"
TICKET="${TICKET:-$WORK/root_ticket.der}"
SEP_FW="${SEP_FW:-$WORK/extracted/Firmware/all_flash/sep-firmware.n104.RELEASE.im4p}"
SEP_ROM="${SEP_ROM:-$WORK/AppleSEPROM-Cebu-B1}"
INITRD="${INITRD:-$WORK/arm64eSURamDisk.dmg}"

for req in "$QEMU_BIN" "$KERNEL" "$DTB"; do
    if [ ! -f "$req" ]; then
        echo "ERROR: Missing required file: $req" >&2
        exit 1
    fi
done

MACHINE="t8030,kaslr-off=true"
[ -n "${TRUSTCACHE:-}" ] && [ -f "$TRUSTCACHE" ] && MACHINE="$MACHINE,trustcache=$TRUSTCACHE"
[ -f "$TICKET" ] && MACHINE="$MACHINE,ticket=$TICKET"
[ -f "$SEP_FW" ] && MACHINE="$MACHINE,sep-fw=$SEP_FW"
[ -f "$SEP_ROM" ] && MACHINE="$MACHINE,sep-rom=$SEP_ROM"

EXTRA_ARGS=()
[ -f "$INITRD" ] && EXTRA_ARGS+=(-initrd "$INITRD")

echo "Starting ChefKiss Inferno QEMU (t8030) | RAM=$IOS_RAM | SMP=$IOS_SMP | VNC=$VNC_DISPLAY"
exec "$QEMU_BIN" \
    -M "$MACHINE" \
    -kernel "$KERNEL" \
    -dtb "$DTB" \
    -append "debug=0x14e kextlog=0xffff serial=3 -v rd=md0 wdt=-1" \
    -cpu max \
    -smp "$IOS_SMP" \
    -m "$IOS_RAM" \
    -display "vnc=$VNC_DISPLAY" \
    -serial mon:stdio \
    "${EXTRA_ARGS[@]}"
