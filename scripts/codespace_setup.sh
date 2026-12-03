#!/usr/bin/env bash
set -euo pipefail

# Turnkey GitHub Codespaces setup for ChefKiss Inferno QEMU + official Apple iOS 14.0 (iPhone12,1).
# Works on both Ubuntu 20.04 (universal:2-linux via ubuntu:24.04 Docker runtime) and native Ubuntu 24.04.

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$ROOT_DIR/ios14-work"
QEMU_DIR="$ROOT_DIR/inferno-x86_64"
IPSW_URL="https://updates.cdn-apple.com/2020SummerFCS/fullrestores/001-46828/6A00C15C-8AEB-490E-A468-04E28C68E7C9/iPhone11,8,iPhone12,1_14.0_18A373_Restore.ipsw"
IPSW_SHA1="9d9bc29986dd302e26ccbf9cba069262bd3b2295"
IPSW_PATH="$WORK/iPhone12,1_14.0_18A373_Restore.ipsw"

echo "[1/5] Installing host tools (unzip, curl, noVNC, websockify)..."
sudo rm -f /etc/apt/sources.list.d/yarn.list
sudo apt-get update -y
sudo apt-get install -y --no-install-recommends unzip curl ca-certificates novnc websockify

mkdir -p "$WORK" "$QEMU_DIR"

echo "[2/5] Downloading prebuilt ChefKiss Inferno QEMU (linux-x86_64) from GitHub Actions..."
if [ ! -x "$QEMU_DIR/bin/qemu-system-aarch64" ]; then
    RUN_ID="$(gh run list -R AhmetBaki2131/a05m-ios-qemu --status success -L 1 --json databaseId -q '.[0].databaseId')"
    TMP_DL="$(mktemp -d)"
    gh run download "$RUN_ID" -R AhmetBaki2131/a05m-ios-qemu -n inferno-qemu-linux-x86_64 -D "$TMP_DL"
    tar -xzf "$TMP_DL/inferno-qemu-linux-x86_64.tar.gz" -C "$QEMU_DIR"
    rm -rf "$TMP_DL"
fi

echo "[3/5] Preparing Ubuntu 24.04 runtime for Inferno QEMU..."
. /etc/os-release
if [ "${VERSION_CODENAME:-}" = "noble" ]; then
    sudo apt-get install -y --no-install-recommends \
        libglib2.0-0t64 libpixman-1-0 libslirp0 liblzfse1 libgnutls30t64 \
        libjpeg-turbo8 libpng16-16t64 libusb-1.0-0 liblzo2-2 libsnappy1v5 \
        libssh-4 libzstd1 libgmp10
    LD_LIBRARY_PATH="$QEMU_DIR/lib" "$QEMU_DIR/bin/qemu-system-aarch64" --version
    USE_DOCKER=0
else
    echo "Host is ${VERSION_CODENAME:-unknown}; building lightweight ubuntu:24.04 runtime image (inferno-u24)..."
    docker build -t inferno-u24 - <<'EOF'
FROM ubuntu:24.04
RUN apt-get update -y && apt-get install -y --no-install-recommends \
    libglib2.0-0t64 libpixman-1-0 libslirp0 liblzfse1 libgnutls30t64 \
    libjpeg-turbo8 libpng16-16t64 libusb-1.0-0 liblzo2-2 libsnappy1v5 \
    libssh-4 libzstd1 libgmp10 bash ca-certificates \
    && rm -rf /var/lib/apt/lists/*
EOF
    docker run --rm -v "$QEMU_DIR:/opt/inferno:ro" -e LD_LIBRARY_PATH=/opt/inferno/lib \
        inferno-u24 /opt/inferno/bin/qemu-system-aarch64 --version
    USE_DOCKER=1
fi

echo "[4/5] Downloading official Apple iOS 14.0 (18A373, iPhone12,1) IPSW (5.19 GB)..."
if [ ! -f "$IPSW_PATH" ]; then
    curl -L --fail --retry 3 -C - -o "$IPSW_PATH" "$IPSW_URL"
fi
echo "Verifying SHA-1..."
echo "$IPSW_SHA1  $IPSW_PATH" | sha1sum -c -

echo "[5/5] Unpacking iOS 14.0 boot files and initializing 7 Apple ANS NVMe images..."
bash "$ROOT_DIR/scripts/prepare_ios14.sh" "$IPSW_PATH" "$WORK"

echo ""
echo "Starting noVNC on port 6080 (forwards to VNC 127.0.0.1:5900)..."
pkill -f "websockify.*6080" 2>/dev/null || true
nohup websockify --web=/usr/share/novnc/ 6080 127.0.0.1:5900 > "$WORK/novnc.log" 2>&1 &

echo "SETUP_DONE! noVNC listening on port 6080."
if [ "$USE_DOCKER" = "1" ]; then
    echo "Boot command (restore ramdisk mode):"
    echo "  docker run --rm -it --net=host -v \"$ROOT_DIR:/repo\" -e QEMU_BIN=/repo/inferno-x86_64/bin/qemu-system-aarch64 -e LD_LIBRARY_PATH=/repo/inferno-x86_64/lib -e IOS_RAM=4G inferno-u24 bash /repo/scripts/boot_ios14_vnc.sh --restore /repo/ios14-work"
else
    echo "Boot command (restore ramdisk mode):"
    echo "  QEMU_BIN=$QEMU_DIR/bin/qemu-system-aarch64 LD_LIBRARY_PATH=$QEMU_DIR/lib IOS_RAM=4G bash scripts/boot_ios14_vnc.sh --restore $WORK"
fi
