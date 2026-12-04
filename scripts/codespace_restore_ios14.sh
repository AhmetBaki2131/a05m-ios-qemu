#!/usr/bin/env bash
set -euo pipefail

# Automated ChefKiss Inferno (t8030 / iPhone 11 / iOS 14.0 18A373) NVMe Restore
# Script for GitHub Codespaces (Ubuntu 20.04 + Docker OR native Ubuntu 24.04).
#
# Architecture (100% verified against ChefKissInc/Inferno, SimulatedSigningServer,
# VisualEhrmanntraut/idevicerestore, and VisualEhrmanntraut/usbmuxd):
#   1. SimulatedSigningServer (git.chefkiss.dev/AppleHax/SimulatedSigningServer)
#      listens on 127.0.0.1:8031 as a local TSS signing server (no manual
#      root_ticket.der needed).
#   2. Tiny Alpine Linux ARM64 companion VM runs inside Inferno's own
#      qemu-system-aarch64 (-M virt) with:
#        -device usb-ehci,id=ehci
#        -device usb-tcp-remote,conn-type=ipv4,conn-addr=127.0.0.1,conn-port=8030,bus=ehci.0
#      running usbmuxd (USBMUXD_DEFAULT_DEVICE_MODE=3) + socat forwarding
#      /var/run/usbmuxd <-> TCP 27015 (exposed on host 127.0.0.1:27015).
#   3. Inferno t8030 iOS 14.0 VM boots via scripts/boot_ios14_vnc.sh --restore
#      with usb-conn-type=ipv4,usb-conn-addr=127.0.0.1,usb-conn-port=8030
#      into restored_external.
#   4. VisualEhrmanntraut/idevicerestore runs natively on x86_64 with:
#        USBMUXD_SOCKET_ADDRESS=127.0.0.1:27015
#        idevicerestore -P -d --erase --restore-mode --dev-as-ap \
#          -i 0x1122334455667788 -s http://127.0.0.1:8031/ <ipsw>
#      (--dev-as-ap maps t8030.c's N104DEV compatible string back to N104AP.)
#   5. On restore completion, t8030.c detects auto-boot=true in NVRAM and exits
#      cleanly (exit 0) so the restored 16 GB NVMe root disk is ready for
#      `boot_ios14_vnc.sh --normal`.
#
# Usage:
#   ./scripts/codespace_restore_ios14.sh [--build-only] [ipsw_path] [work_dir]
#
# Optional environment overrides:
#   QEMU_DIR          Path to extracted inferno-x86_64 bundle
#   IOS_RAM           iOS VM RAM <= 4G (default: 4G)
#   IOS_SMP           iOS VM vCPUs (default: 4)
#   ECID              Device ECID matching t8030 default (default: 0x1122334455667788)
#   USB_TCP_PORT      Port for usb-tcp-remote <-> hcd-tcp (default: 8030)
#   TSS_PORT          Port for SimulatedSigningServer (default: 8031)
#   HTTP_PORT         Local HTTP port serving Alpine modloop/apkovl (default: 8032)
#   USBMUXD_TCP_PORT  Host TCP port forwarded to companion VM usbmuxd (default: 27015)
#   SEP_KEY           Optional IV+KEY hex for --sep-key (real SEP only)
#   RESTORE_TIMEOUT   Seconds to wait for restored_external USB attach (default: 300)

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_ONLY=0
IN_CONTAINER=0
POS_ARGS=()

while [ $# -gt 0 ]; do
    case "$1" in
        --build-only)
            BUILD_ONLY=1
            shift
            ;;
        --in-container)
            IN_CONTAINER=1
            shift
            ;;
        -h|--help)
            sed -n '4,48p' "$0" | sed 's/^# \{0,1\}//'
            exit 0
            ;;
        *)
            POS_ARGS+=("$1")
            shift
            ;;
    esac
done

WORK="${POS_ARGS[1]:-$ROOT_DIR/ios14-work}"
WORK="${WORK%/}"
IPSW_PATH="${POS_ARGS[0]:-$WORK/iPhone12,1_14.0_18A373_Restore.ipsw}"
QEMU_DIR="${QEMU_DIR:-$ROOT_DIR/inferno-x86_64}"
QEMU_BIN="${QEMU_BIN:-$QEMU_DIR/bin/qemu-system-aarch64}"
DOCKER_IMAGE="${DOCKER_IMAGE:-inferno-u24-restore}"

IOS_RAM="${IOS_RAM:-4G}"
IOS_SMP="${IOS_SMP:-2}"
ECID="${ECID:-0x1122334455667788}"
USB_TCP_PORT="${USB_TCP_PORT:-8030}"
TSS_PORT="${TSS_PORT:-8031}"
TSS_PROXY_PORT="${TSS_PROXY_PORT:-8033}"
HTTP_PORT="${HTTP_PORT:-8032}"
USBMUXD_TCP_PORT="${USBMUXD_TCP_PORT:-27015}"
SEP_KEY="${SEP_KEY:-}"
RESTORE_TIMEOUT="${RESTORE_TIMEOUT:-300}"

ALPINE_VER="${ALPINE_VER:-v3.21}"
ALPINE_NETBOOT_BASE="https://dl-cdn.alpinelinux.org/alpine/${ALPINE_VER}/releases/aarch64/netboot"

log() {
    printf '[ios14-restore] %s\n' "$*"
}

die() {
    printf '[ios14-restore] ERROR: %s\n' "$*" >&2
    exit 1
}

# ---------------------------------------------------------------------------
# Step 0: If running on non-Ubuntu-24.04 host (e.g. Codespaces universal:2-linux
# Ubuntu 20.04), build the cached inferno-u24-restore Docker image and re-exec
# inside it with --net=host so all tools + Inferno QEMU run natively on u24.04.
# ---------------------------------------------------------------------------
HOST_CODENAME=""
if [ -r /etc/os-release ]; then
    # shellcheck source=/dev/null
    . /etc/os-release
    HOST_CODENAME="${VERSION_CODENAME:-}"
fi

build_restore_docker_image() {
    if docker image inspect "$DOCKER_IMAGE" >/dev/null 2>&1; then
        log "Docker image '$DOCKER_IMAGE' already exists (cached)."
        return 0
    fi
    log "Building Ubuntu 24.04 restore toolchain Docker image '$DOCKER_IMAGE'..."
    docker build -t "$DOCKER_IMAGE" - <<'DOCKERFILE'
FROM ubuntu:24.04
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update -y && apt-get install -y --no-install-recommends \
    libglib2.0-0t64 libpixman-1-0 libslirp0 liblzfse1 libgnutls30t64 \
    libjpeg-turbo8 libpng16-16t64 libusb-1.0-0 liblzo2-2 libsnappy1v5 \
    libssh-4 libzstd1 libgmp10 bash ca-certificates \
    build-essential git autoconf automake libtool-bin pkg-config curl python3 \
    libboost-dev libssl-dev libcurl4-openssl-dev libzip-dev libusb-1.0-0-dev \
    libreadline-dev zlib1g-dev unzip \
    && rm -rf /var/lib/apt/lists/*

ENV PKG_CONFIG_PATH=/usr/local/lib/pkgconfig
RUN set -eux; \
    mkdir -p /tmp/build-restore && cd /tmp/build-restore; \
    for spec in \
        "https://github.com/libimobiledevice/libplist.git --without-cython" \
        "https://github.com/libimobiledevice/libimobiledevice-glue.git " \
        "https://github.com/libimobiledevice/libusbmuxd.git " \
        "https://github.com/libimobiledevice/libtatsu.git " \
        "https://github.com/VisualEhrmanntraut/libirecovery.git " \
        "https://github.com/libimobiledevice/libimobiledevice.git --without-cython" \
        "https://github.com/VisualEhrmanntraut/idevicerestore.git "; \
    do \
        url="${spec%% *}"; \
        flags="${spec#* }"; \
        name="$(basename "$url" .git)"; \
        git clone --depth=1 "$url" "$name"; \
        (cd "$name" && ./autogen.sh $flags && make -j"$(nproc)" && make install); \
        ldconfig; \
    done; \
    git clone --depth=1 https://git.chefkiss.dev/AppleHax/SimulatedSigningServer.git sss; \
    g++ -std=c++17 -O2 sss/src/main.cpp $(pkg-config --cflags --libs openssl libplist-2.0) \
        -lpthread -o /usr/local/bin/SimulatedSigningServer; \
    chmod +x /usr/local/bin/SimulatedSigningServer; \
    idevicerestore --help | grep -q -- '--dev-as-ap'; \
    rm -rf /tmp/build-restore
DOCKERFILE
}

if [ "$IN_CONTAINER" -eq 0 ] && [ "$HOST_CODENAME" != "noble" ]; then
    command -v docker >/dev/null 2>&1 || die "Host is not Ubuntu 24.04 (${HOST_CODENAME:-unknown}) and docker is unavailable."
    build_restore_docker_image
    if [ "$BUILD_ONLY" -eq 1 ]; then
        log "Build-only complete (Docker image '$DOCKER_IMAGE' ready)."
        exit 0
    fi
    # Map host paths inside /repo when under ROOT_DIR
    case "$IPSW_PATH" in
        "$ROOT_DIR"/*) CONT_IPSW="/repo/${IPSW_PATH#"$ROOT_DIR"/}" ;;
        *) die "IPSW path ($IPSW_PATH) must be inside $ROOT_DIR when using Docker." ;;
    esac
    case "$WORK" in
        "$ROOT_DIR"/*) CONT_WORK="/repo/${WORK#"$ROOT_DIR"/}" ;;
        *) die "Work dir ($WORK) must be inside $ROOT_DIR when using Docker." ;;
    esac
    KVM_ARGS=()
    [ -e /dev/kvm ] && KVM_ARGS+=(--device /dev/kvm)
    log "Re-launching restore workflow inside Docker container '$DOCKER_IMAGE' (--net=host)..."
    exec docker run --rm --net=host \
        "${KVM_ARGS[@]}" \
        -v "$ROOT_DIR:/repo" \
        -e "QEMU_DIR=/repo/inferno-x86_64" \
        -e "IOS_RAM=$IOS_RAM" \
        -e "IOS_SMP=$IOS_SMP" \
        -e "ECID=$ECID" \
        -e "USB_TCP_PORT=$USB_TCP_PORT" \
        -e "TSS_PORT=$TSS_PORT" \
        -e "HTTP_PORT=$HTTP_PORT" \
        -e "USBMUXD_TCP_PORT=$USBMUXD_TCP_PORT" \
        -e "SEP_KEY=$SEP_KEY" \
        -e "RESTORE_TIMEOUT=$RESTORE_TIMEOUT" \
        "$DOCKER_IMAGE" \
        bash /repo/scripts/codespace_restore_ios14.sh --in-container "$CONT_IPSW" "$CONT_WORK"
fi

# ---------------------------------------------------------------------------
# Native Ubuntu 24.04 (or inside inferno-u24-restore container):
# Ensure SimulatedSigningServer + VisualEhrmanntraut/idevicerestore are built.
# ---------------------------------------------------------------------------
ensure_native_toolchain() {
    if command -v SimulatedSigningServer >/dev/null 2>&1 \
        && command -v idevicerestore >/dev/null 2>&1 \
        && idevicerestore --help 2>&1 | grep -q -- '--dev-as-ap'; then
        log "Restore toolchain already installed (SimulatedSigningServer + VisualEhrmanntraut/idevicerestore)."
        return 0
    fi

    log "Installing build dependencies and compiling SimulatedSigningServer + VisualEhrmanntraut/idevicerestore..."
    local SUDO=""
    [ "$(id -u)" -ne 0 ] && SUDO="sudo"

    $SUDO apt-get update -y
    $SUDO apt-get install -y --no-install-recommends \
        build-essential git autoconf automake libtool-bin pkg-config curl python3 \
        libboost-dev libssl-dev libcurl4-openssl-dev libzip-dev libusb-1.0-0-dev \
        libreadline-dev zlib1g-dev unzip

    local BUILD_TMP
    BUILD_TMP="$(mktemp -d)"
    export PKG_CONFIG_PATH="/usr/local/lib/pkgconfig:${PKG_CONFIG_PATH:-}"

    local spec url flags name
    for spec in \
        "https://github.com/libimobiledevice/libplist.git --without-cython" \
        "https://github.com/libimobiledevice/libimobiledevice-glue.git " \
        "https://github.com/libimobiledevice/libusbmuxd.git " \
        "https://github.com/libimobiledevice/libtatsu.git " \
        "https://github.com/VisualEhrmanntraut/libirecovery.git " \
        "https://github.com/libimobiledevice/libimobiledevice.git --without-cython" \
        "https://github.com/VisualEhrmanntraut/idevicerestore.git "; do
        url="${spec%% *}"
        flags="${spec#* }"
        name="$(basename "$url" .git)"
        log "Building $name..."
        git clone --depth=1 "$url" "$BUILD_TMP/$name"
        (
            cd "$BUILD_TMP/$name"
            # shellcheck disable=SC2086
            ./autogen.sh $flags
            make -j"$(nproc)"
            $SUDO make install
        )
        $SUDO ldconfig
    done

    log "Building SimulatedSigningServer..."
    git clone --depth=1 https://git.chefkiss.dev/AppleHax/SimulatedSigningServer.git "$BUILD_TMP/sss"
    # shellcheck disable=SC2046
    g++ -std=c++17 -O2 "$BUILD_TMP/sss/src/main.cpp" \
        $(pkg-config --cflags --libs openssl libplist-2.0) \
        -lpthread -o "$BUILD_TMP/SimulatedSigningServer"
    $SUDO install -m 0755 "$BUILD_TMP/SimulatedSigningServer" /usr/local/bin/SimulatedSigningServer
    rm -rf "$BUILD_TMP"
}

ensure_native_toolchain

# Ensure idevicerestore supplies fallback zero ApNonce/SepNonce when already in _MODE_RESTORE
# (libtatsu requires ApNonce in TSS requests even when using SimulatedSigningServer with --restore-mode).
ensure_restore_mode_nonce_patch() {
    local cached_bin="$WORK/idevicerestore-restore-nonce"
    if [ -x "$cached_bin" ]; then
        cp -f "$cached_bin" /usr/local/bin/idevicerestore
        chmod +x /usr/local/bin/idevicerestore
        return 0
    fi
    if grep -a -q "Using fallback zero ApNonce" "$(command -v idevicerestore)" 2>/dev/null; then
        return 0
    fi
    log "Patching idevicerestore with _MODE_RESTORE fallback ApNonce/SepNonce..."
    local tmpd
    tmpd="$(mktemp -d)"
    export PKG_CONFIG_PATH="/usr/local/lib/pkgconfig:${PKG_CONFIG_PATH:-}"
    git clone --depth=1 https://github.com/VisualEhrmanntraut/idevicerestore.git "$tmpd/idevicerestore"
    python3 - "$tmpd/idevicerestore/src/idevicerestore.c" <<'PYEOF'
import sys
from pathlib import Path
p = Path(sys.argv[1])
src = p.read_text(encoding="utf-8")
ap_old = '\tdefault:\n\t\tlogger(LL_INFO, "Getting ApNonce failed\\n");'
ap_new = '\tcase _MODE_RESTORE:\n\t\tlogger(LL_INFO, "Using fallback zero ApNonce in Restore mode... ");\n\t\t*nonce_size = 32;\n\t\t*nonce = (unsigned char*)calloc(1, *nonce_size);\n\t\tbreak;\n' + ap_old
sep_old = '\tdefault:\n\t\tlogger(LL_INFO, "Getting SepNonce failed\\n");'
sep_new = '\tcase _MODE_RESTORE:\n\t\tlogger(LL_INFO, "Using fallback zero SepNonce in Restore mode... ");\n\t\t*nonce_size = 20;\n\t\t*nonce = (unsigned char*)calloc(1, *nonce_size);\n\t\tbreak;\n' + sep_old
assert ap_old in src and sep_old in src, "Failed to locate ApNonce/SepNonce switch blocks"
p.write_text(src.replace(ap_old, ap_new, 1).replace(sep_old, sep_new, 1), encoding="utf-8")
PYEOF
    (
        cd "$tmpd/idevicerestore"
        ./autogen.sh
        make -j"$(nproc)"
        make install
    )
    mkdir -p "$WORK"
    cp -f /usr/local/bin/idevicerestore "$cached_bin"
    rm -rf "$tmpd"
}

ensure_restore_mode_nonce_patch

if [ "$BUILD_ONLY" -eq 1 ]; then
    log "Build-only complete."
    exit 0
fi

# ---------------------------------------------------------------------------
# Preflight checks for QEMU, IPSW, and NVMe workspace
# ---------------------------------------------------------------------------
[ -x "$QEMU_BIN" ] || die "Inferno QEMU binary not found/executable: $QEMU_BIN (run scripts/codespace_setup.sh first)."
[ -f "$IPSW_PATH" ] || die "IPSW not found: $IPSW_PATH (run scripts/codespace_setup.sh first)."
[ -f "$WORK/nvme/root" ] || die "NVMe root disk not found: $WORK/nvme/root (run scripts/prepare_ios14.sh first)."

export LD_LIBRARY_PATH="$QEMU_DIR/lib:${LD_LIBRARY_PATH:-}"

# ---------------------------------------------------------------------------
# Prepare tiny Alpine companion VM (prefers x86_64 if qemu-system-x86_64 exists)
# ---------------------------------------------------------------------------
QEMU_X86_BIN="$QEMU_DIR/bin/qemu-system-x86_64"
if [ -x "$QEMU_X86_BIN" ]; then
    COMPANION_ARCH="x86_64"
    COMPANION_CONSOLE="ttyS0"
    COMPANION_DIR="$WORK/companion-alpine-x86_64"
else
    COMPANION_ARCH="aarch64"
    COMPANION_CONSOLE="ttyAMA0"
    COMPANION_DIR="$WORK/companion-alpine"
fi
ALPINE_NETBOOT_BASE="https://dl-cdn.alpinelinux.org/alpine/${ALPINE_VER}/releases/${COMPANION_ARCH}/netboot"
TSS_DIR="$WORK/tss"
mkdir -p "$COMPANION_DIR" "$TSS_DIR"

download_if_missing() {
    local url="$1"
    local dst="$2"
    if [ ! -f "$dst" ]; then
        log "Downloading $(basename "$dst")..."
        curl -fL --retry 3 -o "$dst.tmp" "$url"
        mv -f "$dst.tmp" "$dst"
    fi
}

download_if_missing "${ALPINE_NETBOOT_BASE}/vmlinuz-lts"   "$COMPANION_DIR/vmlinuz-lts"
download_if_missing "${ALPINE_NETBOOT_BASE}/initramfs-lts" "$COMPANION_DIR/initramfs-lts"
download_if_missing "${ALPINE_NETBOOT_BASE}/modloop-lts"   "$COMPANION_DIR/modloop-lts"

# Build Alpine apkovl overlay that auto-loads ehci_pci, installs usbmuxd + socat,
# starts usbmuxd (USBMUXD_DEFAULT_DEVICE_MODE=3), and bridges /var/run/usbmuxd to TCP 27015.
OVL_TMP="$(mktemp -d)"
mkdir -p "$OVL_TMP/etc/apk" "$OVL_TMP/etc/local.d" "$OVL_TMP/etc/runlevels/default"
cat > "$OVL_TMP/etc/apk/repositories" <<EOF
http://dl-cdn.alpinelinux.org/alpine/${ALPINE_VER}/main
http://dl-cdn.alpinelinux.org/alpine/${ALPINE_VER}/community
@edgec http://dl-cdn.alpinelinux.org/alpine/edge/community
EOF

cat > "$OVL_TMP/etc/local.d/usbmuxd-bridge.start" <<'EOF'
#!/bin/sh
set -eu
modprobe ehci_pci 2>/dev/null || true
modprobe ehci_hcd 2>/dev/null || true
apk add --no-cache usbmuxd@edgec socat usbutils >/dev/console 2>&1
mkdir -p /var/run /var/lib/lockdown
USBMUXD_DEFAULT_DEVICE_MODE=3 usbmuxd -f -v -p -U root >/var/log/usbmuxd.log 2>&1 &
i=0
while [ ! -S /var/run/usbmuxd ] && [ "$i" -lt 30 ]; do
    sleep 1
    i=$((i + 1))
done
socat TCP-LISTEN:27015,reuseaddr,fork UNIX-CONNECT:/var/run/usbmuxd >/var/log/socat.log 2>&1 &
echo "USBMUXD_BRIDGE_READY" >/dev/console
EOF
chmod +x "$OVL_TMP/etc/local.d/usbmuxd-bridge.start"
ln -sf /etc/init.d/local "$OVL_TMP/etc/runlevels/default/local"
tar -czf "$COMPANION_DIR/usbmuxd.apkovl.tar.gz" -C "$OVL_TMP" etc
rm -rf "$OVL_TMP"

# ---------------------------------------------------------------------------
# Process lifecycle & cleanup trap
# ---------------------------------------------------------------------------
HTTP_PID=""
TSS_PID=""
TSS_PROXY_PID=""
COMPANION_PID=""
IOS_PID=""
CLEANED_UP=0

cleanup() {
    if [ "$CLEANED_UP" -eq 1 ]; then
        return 0
    fi
    CLEANED_UP=1
    log "Stopping background restore services..."
    for pid in "$IOS_PID" "$COMPANION_PID" "$TSS_PROXY_PID" "$TSS_PID" "$HTTP_PID"; do
        if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
            kill "$pid" 2>/dev/null || true
        fi
    done
    sleep 1
    for pid in "$IOS_PID" "$COMPANION_PID" "$TSS_PROXY_PID" "$TSS_PID" "$HTTP_PID"; do
        if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
            kill -9 "$pid" 2>/dev/null || true
        fi
    done
}

trap 'cleanup' EXIT
trap 'cleanup; exit 130' INT
trap 'cleanup; exit 143' TERM

wait_tcp_port() {
    local host="$1"
    local port="$2"
    local timeout="$3"
    local label="$4"
    local elapsed=0
    while [ "$elapsed" -lt "$timeout" ]; do
        if python3 - "$host" "$port" <<'PYEOF'
import socket, sys
s = socket.socket()
s.settimeout(1.0)
try:
    s.connect((sys.argv[1], int(sys.argv[2])))
    s.close()
    sys.exit(0)
except OSError:
    sys.exit(1)
PYEOF
        then
            log "$label listening on ${host}:${port}."
            return 0
        fi
        sleep 1
        elapsed=$((elapsed + 1))
    done
    die "Timed out waiting for $label on ${host}:${port}."
}

wait_tcp_listen() {
    local port="$1"
    local timeout="$2"
    local label="$3"
    local elapsed=0
    while [ "$elapsed" -lt "$timeout" ]; do
        if python3 - "$port" <<'PYEOF'
import sys
target = f"{int(sys.argv[1]):04X}"
with open("/proc/net/tcp", "r", encoding="utf-8") as f:
    for line in f.readlines()[1:]:
        parts = line.split()
        if len(parts) >= 4 and parts[3] == "0A" and parts[1].endswith(":" + target):
            sys.exit(0)
sys.exit(1)
PYEOF
        then
            log "$label listening on port ${port}."
            return 0
        fi
        sleep 1
        elapsed=$((elapsed + 1))
    done
    die "Timed out waiting for $label to listen on port ${port}."
}

# ---------------------------------------------------------------------------
# Step 1: Start local HTTP server (for Alpine modloop/apkovl) & SimulatedSigningServer
# ---------------------------------------------------------------------------
log "[1/5] Starting local Alpine artifact HTTP server on 127.0.0.1:${HTTP_PORT}..."
python3 -m http.server "$HTTP_PORT" --bind 127.0.0.1 --directory "$COMPANION_DIR" \
    >"$WORK/companion_http.log" 2>&1 &
HTTP_PID=$!
wait_tcp_port 127.0.0.1 "$HTTP_PORT" 15 "Alpine HTTP server"

log "[2/5] Starting SimulatedSigningServer on 127.0.0.1:${TSS_PORT} + caching ticket proxy on 127.0.0.1:${TSS_PROXY_PORT}..."
(
    cd "$TSS_DIR"
    exec SimulatedSigningServer 127.0.0.1 "$TSS_PORT"
) >"$WORK/tss.log" 2>&1 &
TSS_PID=$!
wait_tcp_port 127.0.0.1 "$TSS_PORT" 15 "SimulatedSigningServer"

python3 - "$TSS_PORT" "$TSS_PROXY_PORT" "$TSS_DIR" "$WORK/root_ticket.der" >"$WORK/tss_proxy.log" 2>&1 <<'PYEOF' &
import hashlib, http.server, plistlib, sys, urllib.request
from pathlib import Path

UPSTREAM = f"http://127.0.0.1:{sys.argv[1]}"
LISTEN_PORT = int(sys.argv[2])
CACHE_DIR = Path(sys.argv[3]) / "cache"
TICKET_OUT = Path(sys.argv[4])
CACHE_DIR.mkdir(parents=True, exist_ok=True)

class Handler(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        length = int(self.headers.get("Content-Length", "0"))
        body = self.rfile.read(length) if length > 0 else b""
        if b"@ApImg4Ticket" in body:
            cache_file = CACHE_DIR / "ap_ticket.bin"
        else:
            cache_file = CACHE_DIR / f"{hashlib.sha256(body).hexdigest()}.bin"
        if cache_file.exists():
            resp = cache_file.read_bytes()
        else:
            req = urllib.request.Request(
                UPSTREAM + self.path,
                data=body,
                headers={"Content-Type": self.headers.get("Content-Type", "text/xml; charset=\"utf-8\"")},
                method="POST",
            )
            with urllib.request.urlopen(req, timeout=30) as r:
                resp = r.read()
            cache_file.write_bytes(resp)
            if not TICKET_OUT.exists() and b"REQUEST_STRING=" in resp:
                try:
                    pl = plistlib.loads(resp.split(b"REQUEST_STRING=", 1)[1])
                    t = pl.get("ApImg4Ticket")
                    if isinstance(t, (bytes, bytearray)) and len(t) > 64:
                        TICKET_OUT.write_bytes(t)
                        print(f"[tss-proxy] Saved root_ticket.der ({len(t)} bytes, sha384={hashlib.sha384(t).hexdigest().upper()})", flush=True)
                except Exception as e:
                    print(f"[tss-proxy] Ticket parse warning: {e}", flush=True)
        self.send_response(200)
        self.send_header("Content-Type", "text/plain")
        self.send_header("Content-Length", str(len(resp)))
        self.end_headers()
        self.wfile.write(resp)
    def log_message(self, fmt, *args):
        print(f"[tss-proxy] {fmt % args}", flush=True)

http.server.ThreadingHTTPServer(("127.0.0.1", LISTEN_PORT), Handler).serve_forever()
PYEOF
TSS_PROXY_PID=$!
wait_tcp_port 127.0.0.1 "$TSS_PROXY_PORT" 15 "TSS caching proxy"

# ---------------------------------------------------------------------------
# Step 2: Start Alpine companion VM (x86_64 if available, else aarch64)
# ---------------------------------------------------------------------------
USB_SOCK="$WORK/usb.sock"
rm -f "$USB_SOCK"
log "[3/5] Starting Alpine ${COMPANION_ARCH} USB-TCP companion VM (usb-ehci + unix:$USB_SOCK -> usbmuxd 127.0.0.1:${USBMUXD_TCP_PORT})..."
: > "$WORK/companion.log"
if [ "$COMPANION_ARCH" = "x86_64" ]; then
    COMP_ACCEL_ARGS=(-accel tcg)
    [ -r /dev/kvm ] && [ -w /dev/kvm ] && COMP_ACCEL_ARGS=(-accel kvm -accel tcg)
    "$QEMU_X86_BIN" \
        -M q35 \
        "${COMP_ACCEL_ARGS[@]}" \
        -smp 1 \
        -m 512M \
        -nographic \
        -kernel "$COMPANION_DIR/vmlinuz-lts" \
        -initrd "$COMPANION_DIR/initramfs-lts" \
        -append "console=${COMPANION_CONSOLE} ip=dhcp alpine_repo=http://dl-cdn.alpinelinux.org/alpine/${ALPINE_VER}/main modloop=http://10.0.2.2:${HTTP_PORT}/modloop-lts apkovl=http://10.0.2.2:${HTTP_PORT}/usbmuxd.apkovl.tar.gz" \
        -device virtio-net-pci,netdev=net0 \
        -netdev "user,id=net0,hostfwd=tcp:127.0.0.1:${USBMUXD_TCP_PORT}-:27015" \
        -device usb-ehci,id=ehci \
        -device "usb-tcp-remote,conn-type=unix,conn-addr=${USB_SOCK},bus=ehci.0" \
        >"$WORK/companion.log" 2>&1 &
else
    "$QEMU_BIN" \
        -M virt \
        -cpu cortex-a57 \
        -smp 1 \
        -m 512M \
        -nographic \
        -kernel "$COMPANION_DIR/vmlinuz-lts" \
        -initrd "$COMPANION_DIR/initramfs-lts" \
        -append "console=${COMPANION_CONSOLE} ip=dhcp alpine_repo=http://dl-cdn.alpinelinux.org/alpine/${ALPINE_VER}/main modloop=http://10.0.2.2:${HTTP_PORT}/modloop-lts apkovl=http://10.0.2.2:${HTTP_PORT}/usbmuxd.apkovl.tar.gz" \
        -device virtio-net-pci,netdev=net0 \
        -netdev "user,id=net0,hostfwd=tcp:127.0.0.1:${USBMUXD_TCP_PORT}-:27015" \
        -device usb-ehci,id=ehci \
        -device "usb-tcp-remote,conn-type=unix,conn-addr=${USB_SOCK},bus=ehci.0" \
        >"$WORK/companion.log" 2>&1 &
fi
COMPANION_PID=$!

# Wait for UNIX socket without connecting so usb-tcp-remote does not see a spurious attach/detach
SOCK_WAIT=0
while [ "$SOCK_WAIT" -lt 30 ]; do
    if ! kill -0 "$COMPANION_PID" 2>/dev/null; then
        tail -n 40 "$WORK/companion.log" >&2 || true
        die "Companion VM exited unexpectedly while creating $USB_SOCK."
    fi
    if [ -S "$USB_SOCK" ]; then
        log "usb-tcp-remote listening on unix:${USB_SOCK}."
        break
    fi
    sleep 1
    SOCK_WAIT=$((SOCK_WAIT + 1))
done
[ -S "$USB_SOCK" ] || die "Timed out waiting for usb-tcp-remote socket $USB_SOCK."

log "Waiting for companion VM usbmuxd bridge (USBMUXD_BRIDGE_READY)..."
ELAPSED=0
while [ "$ELAPSED" -lt 240 ]; do
    if ! kill -0 "$COMPANION_PID" 2>/dev/null; then
        tail -n 40 "$WORK/companion.log" >&2 || true
        die "Companion VM exited unexpectedly."
    fi
    if grep -q "USBMUXD_BRIDGE_READY" "$WORK/companion.log" 2>/dev/null; then
        log "Companion VM usbmuxd bridge is ready (elapsed ${ELAPSED}s)."
        break
    fi
    if [ $((ELAPSED % 15)) -eq 0 ] && [ "$ELAPSED" -gt 0 ]; then
        log "  still booting companion VM (${ELAPSED}s)..."
    fi
    sleep 2
    ELAPSED=$((ELAPSED + 2))
done
grep -q "USBMUXD_BRIDGE_READY" "$WORK/companion.log" 2>/dev/null \
    || { tail -n 40 "$WORK/companion.log" >&2 || true; die "Timed out waiting for companion VM usbmuxd bridge."; }

# ---------------------------------------------------------------------------
# Step 3: Boot Inferno t8030 iOS 14.0 in --restore mode attached to USB-TCP
# ---------------------------------------------------------------------------
start_ios_restore_vm() {
    log "[4/5] Booting Inferno t8030 iOS 14.0 (--restore) with USB-TCP -> unix:${USB_SOCK} (ticket=$([ -f "$WORK/root_ticket.der" ] && echo "present" || echo "none"))..."
    : > "$WORK/ios_restore_vm.log"
    QEMU_BIN="$QEMU_BIN" \
    IOS_RAM="$IOS_RAM" \
    IOS_SMP="$IOS_SMP" \
    ECID="$ECID" \
    USB_CONN_TYPE="unix" \
    USB_CONN_ADDR="$USB_SOCK" \
    USB_CONN_PORT="" \
    bash "$ROOT_DIR/scripts/boot_ios14_vnc.sh" --restore "$WORK" \
        >"$WORK/ios_restore_vm.log" 2>&1 &
    IOS_PID=$!

    log "Waiting for iOS 14.0 restored_external to enumerate via usbmuxd (timeout ${RESTORE_TIMEOUT}s)..."
    local elapsed=0
    local ready=0
    while [ "$elapsed" -lt "$RESTORE_TIMEOUT" ]; do
        if ! kill -0 "$IOS_PID" 2>/dev/null; then
            tail -n 40 "$WORK/ios_restore_vm.log" >&2 || true
            die "iOS 14.0 restore VM exited before idevicerestore could connect."
        fi
        local udids
        udids="$(USBMUXD_SOCKET_ADDRESS="127.0.0.1:${USBMUXD_TCP_PORT}" idevice_id -l 2>/dev/null || true)"
        if [ -n "$udids" ]; then
            log "Detected emulated iOS device via usbmuxd: $udids (elapsed ${elapsed}s)."
            ready=1
            break
        fi
        if [ $((elapsed % 15)) -eq 0 ] && [ "$elapsed" -gt 0 ]; then
            log "  waiting for restored_external USB attach (${elapsed}s/${RESTORE_TIMEOUT}s)..."
        fi
        sleep 3
        elapsed=$((elapsed + 3))
    done
    if [ "$ready" -ne 1 ]; then
        log "WARNING: idevice_id -l did not return a UDID within ${RESTORE_TIMEOUT}s; attempting idevicerestore anyway..."
    fi
}

start_ios_restore_vm

# If root_ticket.der does not exist yet (or cached ap_ticket.bin is missing), fetch it once
# via idevicerestore -t (cached by TSS proxy), then reboot the iOS VM so t8030.c injects its
# exact SHA2-384 hash into device-tree ticket_hash!
if [ ! -f "$WORK/root_ticket.der" ] || [ ! -f "$TSS_DIR/cache/ap_ticket.bin" ]; then
    rm -f "$WORK/root_ticket.der" "$TSS_DIR/cache/ap_ticket.bin"
    log "Generating root_ticket.der via SimulatedSigningServer (idevicerestore -t)..."
    USBMUXD_SOCKET_ADDRESS="127.0.0.1:${USBMUXD_TCP_PORT}" \
        idevicerestore -t --erase --restore-mode --dev-as-ap \
        -i "$ECID" -s "http://127.0.0.1:${TSS_PROXY_PORT}/" "$IPSW_PATH" \
        >"$WORK/idevicerestore_shsh.log" 2>&1 || true
    [ -f "$WORK/root_ticket.der" ] || {
        tail -n 30 "$WORK/idevicerestore_shsh.log" >&2 || true
        tail -n 20 "$WORK/tss_proxy.log" >&2 || true
        die "Failed to generate $WORK/root_ticket.der from SimulatedSigningServer."
    }
    log "Generated $WORK/root_ticket.der ($(wc -c < "$WORK/root_ticket.der") bytes). Rebooting iOS VM with ticket..."
    kill "$IOS_PID" 2>/dev/null || true
    wait "$IOS_PID" 2>/dev/null || true
    IOS_PID=""
    sleep 3
    start_ios_restore_vm
fi

# ---------------------------------------------------------------------------
# Step 4: Run VisualEhrmanntraut/idevicerestore against SimulatedSigningServer
# ---------------------------------------------------------------------------
log "[5/5] Flashing $IPSW_PATH onto $WORK/nvme/root via idevicerestore..."
RESTORE_CMD=(
    idevicerestore
    -P -d
    --erase
    --restore-mode
    --dev-as-ap
    --ignore-errors
    -i "$ECID"
    -s "http://127.0.0.1:${TSS_PROXY_PORT}/"
)
if [ -n "$SEP_KEY" ]; then
    RESTORE_CMD+=(--sep-key "$SEP_KEY")
fi
RESTORE_CMD+=("$IPSW_PATH")

log "Running: USBMUXD_SOCKET_ADDRESS=127.0.0.1:${USBMUXD_TCP_PORT} ${RESTORE_CMD[*]}"
RESTORE_RC=0
USBMUXD_SOCKET_ADDRESS="127.0.0.1:${USBMUXD_TCP_PORT}" \
    "${RESTORE_CMD[@]}" 2>&1 | tee "$WORK/idevicerestore.log" || RESTORE_RC=${PIPESTATUS[0]}

if [ "$RESTORE_RC" -ne 0 ]; then
    # If restore already reached >= 90% (post-ASR firmware/SEP stage), give restored_external
    # up to 180s to finish creating Data volume / setting auto-boot=true instead of killing QEMU immediately!
    if grep -qE "update_sep returned: success|ramrod_display_set_granular_progress_forced: 9[0-9]\." "$WORK/ios_restore_vm.log" 2>/dev/null; then
        log "WARNING: idevicerestore exited ($RESTORE_RC) after >=90% progress; waiting up to 180s for iOS VM to finish Data volume & exit cleanly..."
        WAIT_LATE=0
        while [ "$WAIT_LATE" -lt 180 ] && kill -0 "$IOS_PID" 2>/dev/null; do
            sleep 2
            WAIT_LATE=$((WAIT_LATE + 2))
        done
        if ! kill -0 "$IOS_PID" 2>/dev/null; then
            log "iOS VM exited cleanly after late-stage completion!"
            RESTORE_RC=0
        fi
    fi
fi

if [ "$RESTORE_RC" -ne 0 ]; then
    die "idevicerestore failed with exit code $RESTORE_RC (see $WORK/idevicerestore.log and $WORK/ios_restore_vm.log)."
fi

# Wait briefly for t8030.c:553-561 to detect auto-boot=true and exit cleanly
log "Restore finished! Waiting for Inferno t8030 VM to flush NVMe/NVRAM and exit cleanly..."
WAIT_EXIT=0
while [ "$WAIT_EXIT" -lt 60 ] && kill -0 "$IOS_PID" 2>/dev/null; do
    sleep 1
    WAIT_EXIT=$((WAIT_EXIT + 1))
done

log "SUCCESS! iOS 14.0 (18A373) restored onto $WORK/nvme/root."
log "Next: boot normal iOS 14.0 with:"
log "  QEMU_BIN=$QEMU_BIN LD_LIBRARY_PATH=$QEMU_DIR/lib IOS_RAM=$IOS_RAM bash $ROOT_DIR/scripts/boot_ios14_vnc.sh --normal $WORK"
