#!/usr/bin/env bash
set -euo pipefail

# Unpack an official Apple iOS 14.0 (iPhone12,1 / iPhone 11) IPSW for ChefKiss Inferno (t8030).
# Usage: ./prepare_ios14.sh /path/to/iPhone12,1_14.0_18A373_Restore.ipsw [work_dir]

if [ $# -lt 1 ]; then
    echo "Usage: $0 <iPhone12,1_iOS14.ipsw> [work_dir]" >&2
    exit 1
fi

IPSW="$1"
WORK="${2:-$PWD/ios14-work}"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
QEMU_IMG="${QEMU_IMG:-$SCRIPT_DIR/bin/qemu-img}"
[ -x "$QEMU_IMG" ] || QEMU_IMG="$(command -v qemu-img)"

if [ ! -f "$IPSW" ]; then
    echo "ERROR: IPSW not found: $IPSW" >&2
    exit 1
fi

mkdir -p "$WORK/extracted"
echo "[1/3] Extracting key boot files from IPSW..."
unzip -o "$IPSW" \
    "kernelcache.release.iphone12b" \
    "Firmware/all_flash/DeviceTree.n104ap.im4p" \
    "Firmware/all_flash/sep-firmware.n104.RELEASE.im4p" \
    "Firmware/*.dmg.trustcache" \
    -d "$WORK/extracted" || true

echo "[2/3] Creating 16G NVMe qcow2 disk image (if missing)..."
if [ ! -f "$WORK/ios14_nvme.qcow2" ]; then
    "$QEMU_IMG" create -f qcow2 "$WORK/ios14_nvme.qcow2" 16G
fi

echo "[3/3] Extracted files in $WORK/extracted:"
find "$WORK/extracted" -maxdepth 4 -type f -exec ls -lh {} +
echo ""
echo "Next: place your root_ticket.der / static_tc / ramdisk or rootfs in $WORK and run boot_ios14_vnc.sh"
