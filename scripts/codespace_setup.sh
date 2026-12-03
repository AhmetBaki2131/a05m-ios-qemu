#!/usr/bin/env bash
set -euo pipefail

# Turnkey GitHub Codespaces setup for ChefKiss Inferno QEMU + official Apple iOS 14.0 (iPhone12,1).
# Usage:
#   bash scripts/codespace_setup.sh --deps-only   (run automatically on Codespace creation)
#   bash scripts/codespace_setup.sh               (download Inferno x86_64 + Apple iOS 14.0 IPSW + unpack + start noVNC)

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$ROOT_DIR/ios14-work"
QEMU_DIR="$ROOT_DIR/inferno-x86_64"
IPSW_URL="https://updates.cdn-apple.com/2020SummerFCS/fullrestores/001-46828/6A00C15C-8AEB-490E-A468-04E28C68E7C9/iPhone11,8,iPhone12,1_14.0_18A373_Restore.ipsw"
IPSW_SHA1="9d9bc29986dd302e26ccbf9cba069262bd3b2295"
IPSW_PATH="$WORK/iPhone12,1_14.0_18A373_Restore.ipsw"

echo "[1/4] Installing runtime libraries + noVNC..."
sudo apt-get update -y
sudo apt-get install -y --no-install-recommends \
    libglib2.0-0t64 libpixman-1-0 libslirp0 liblzfse1 libgnutls30t64 \
    libjpeg-turbo8 libpng16-16t64 libusb-1.0-0 liblzo2-2 libsnappy1v5 \
    libssh-4 libzstd1 libgmp10 unzip curl ca-certificates novnc websockify

if [ "${1:-}" = "--deps-only" ]; then
    echo "Dependencies installed. Run: bash scripts/codespace_setup.sh"
    exit 0
fi

mkdir -p "$WORK" "$QEMU_DIR"

echo "[2/4] Downloading prebuilt ChefKiss Inferno QEMU (linux-x86_64) from GitHub Actions..."
if [ ! -x "$QEMU_DIR/bin/qemu-system-aarch64" ]; then
    RUN_ID="$(gh run list -R AhmetBaki2131/a05m-ios-qemu --status success -L 1 --json databaseId -q '.[0].databaseId')"
    TMP_DL="$(mktemp -d)"
    gh run download "$RUN_ID" -R AhmetBaki2131/a05m-ios-qemu -n inferno-qemu-linux-x86_64 -D "$TMP_DL"
    tar -xzf "$TMP_DL/inferno-qemu-linux-x86_64.tar.gz" -C "$QEMU_DIR"
    rm -rf "$TMP_DL"
fi
LD_LIBRARY_PATH="$QEMU_DIR/lib" "$QEMU_DIR/bin/qemu-system-aarch64" --version

echo "[3/4] Downloading official Apple iOS 14.0 (18A373, iPhone12,1) IPSW (5.19 GB)..."
if [ ! -f "$IPSW_PATH" ]; then
    curl -L --fail --retry 3 -C - -o "$IPSW_PATH" "$IPSW_URL"
fi
echo "Verifying SHA-1..."
echo "$IPSW_SHA1  $IPSW_PATH" | sha1sum -c -

echo "[4/4] Unpacking iOS 14.0 boot files and creating 16G NVMe image..."
QEMU_IMG="$QEMU_DIR/bin/qemu-img" LD_LIBRARY_PATH="$QEMU_DIR/lib" \
    bash "$ROOT_DIR/scripts/prepare_ios14.sh" "$IPSW_PATH" "$WORK"

echo ""
echo "Starting noVNC on port 6080 (forwards to VNC 127.0.0.1:5900)..."
pkill -f "websockify.*6080" 2>/dev/null || true
nohup websockify --web=/usr/share/novnc/ 6080 127.0.0.1:5900 > "$WORK/novnc.log" 2>&1 &
echo "noVNC ready on port 6080 -> open in Codespaces Ports tab!"
echo "To boot iOS 14:"
echo "  QEMU_BIN=$QEMU_DIR/bin/qemu-system-aarch64 LD_LIBRARY_PATH=$QEMU_DIR/lib IOS_RAM=4G bash scripts/boot_ios14_vnc.sh $WORK"
