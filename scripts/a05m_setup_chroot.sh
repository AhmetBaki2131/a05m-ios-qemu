#!/usr/bin/env sh
set -eu

# Galaxy A05 (SM-A055F, ARM64, SukiSU-Nova root) Ubuntu 24.04 ARM64 chroot setup
# for ChefKiss Inferno QEMU (t8030 / iPhone 11 iOS 14).
#
# Usage:
#   su -c "sh scripts/a05m_setup_chroot.sh [/path/to/inferno-qemu-linux-arm64.tar.gz]"
#
# Key environment overrides:
#   CHROOT_DIR       Target ext4/f2fs directory (default: /data/local/ios-chroot)
#   INFERNO_TARBALL  Path to inferno-qemu-linux-arm64.tar.gz
#   ROOTFS_TARBALL   Optional local ubuntu-base-24.04.*-base-arm64.tar.gz
#   UBUNTU_BASE_URL  Optional direct URL to an Ubuntu 24.04 ARM64 base tarball
#   SD_CARD_DIR      External SD card mount (default: /storage/FA64-191F)
#   FORCE_REINSTALL  Set to 1 to re-extract rootfs even if already present

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
CHROOT_DIR="${CHROOT_DIR:-/data/local/ios-chroot}"
CHROOT_DIR="${CHROOT_DIR%/}"
INFERNO_SUBDIR="/opt/inferno"
INFERNO_DIR="${CHROOT_DIR}${INFERNO_SUBDIR}"
SD_CARD_DIR="${SD_CARD_DIR:-/storage/FA64-191F}"
SD_CARD_DIR="${SD_CARD_DIR%/}"
INFERNO_TARBALL="${1:-${INFERNO_TARBALL:-}}"
ROOTFS_TARBALL="${ROOTFS_TARBALL:-}"
UBUNTU_BASE_INDEX="${UBUNTU_BASE_INDEX:-https://cdimage.ubuntu.com/ubuntu-base/releases/24.04/release}"
UBUNTU_BASE_URL="${UBUNTU_BASE_URL:-}"
DNS_SERVERS="${DNS_SERVERS:-1.1.1.1 8.8.8.8}"
FORCE_REINSTALL="${FORCE_REINSTALL:-0}"
TMP_WORK="${TMP_WORK:-/data/local/tmp/a05m-chroot-setup.$$}"
MOUNTS_ACTIVE=0
CLEANED_UP=0

log() {
    printf '[a05m-setup] %s\n' "$*"
}

die() {
    printf '[a05m-setup] ERROR: %s\n' "$*" >&2
    exit 1
}

is_mounted() {
    _mp_target="$1"
    [ -r /proc/mounts ] || return 1
    while IFS=' ' read -r _dev _mp _rest; do
        if [ "$_mp" = "$_mp_target" ]; then
            return 0
        fi
    done < /proc/mounts
    return 1
}

unmount_one() {
    _mp="$1"
    if is_mounted "$_mp"; then
        umount "$_mp" 2>/dev/null || umount -l "$_mp" 2>/dev/null || true
    fi
}

cleanup() {
    if [ "$CLEANED_UP" -eq 1 ]; then
        return 0
    fi
    CLEANED_UP=1
    if [ "$MOUNTS_ACTIVE" -eq 1 ]; then
        log "Cleaning up chroot mounts..."
        unmount_one "$CHROOT_DIR/dev/shm"
        unmount_one "$CHROOT_DIR/dev/pts"
        unmount_one "$CHROOT_DIR/dev"
        unmount_one "$CHROOT_DIR/sys"
        unmount_one "$CHROOT_DIR/proc"
    fi
    if [ -d "$TMP_WORK" ]; then
        rm -rf "$TMP_WORK" 2>/dev/null || true
    fi
}

trap 'cleanup' EXIT
trap 'cleanup; exit 130' INT
trap 'cleanup; exit 143' TERM

CHROOT_EXE=""
CHROOT_SUBCMD=""

resolve_chroot_bin() {
    for _cand in chroot /system/bin/chroot /vendor/bin/chroot /usr/sbin/chroot /sbin/chroot; do
        _resolved="$(command -v "$_cand" 2>/dev/null || true)"
        if [ -n "$_resolved" ] && [ -x "$_resolved" ]; then
            CHROOT_EXE="$_resolved"
            CHROOT_SUBCMD=""
            return 0
        fi
        if [ -x "$_cand" ]; then
            CHROOT_EXE="$_cand"
            CHROOT_SUBCMD=""
            return 0
        fi
    done
    for _cand in toybox /system/bin/toybox /vendor/bin/toybox; do
        _resolved="$(command -v "$_cand" 2>/dev/null || true)"
        if [ -n "$_resolved" ] && [ -x "$_resolved" ]; then
            CHROOT_EXE="$_resolved"
            CHROOT_SUBCMD="chroot"
            return 0
        fi
        if [ -x "$_cand" ]; then
            CHROOT_EXE="$_cand"
            CHROOT_SUBCMD="chroot"
            return 0
        fi
    done
    for _cand in busybox /data/adb/ksu/bin/busybox /data/adb/magisk/busybox /system/bin/busybox; do
        _resolved="$(command -v "$_cand" 2>/dev/null || true)"
        if [ -n "$_resolved" ] && [ -x "$_resolved" ]; then
            CHROOT_EXE="$_resolved"
            CHROOT_SUBCMD="chroot"
            return 0
        fi
        if [ -x "$_cand" ]; then
            CHROOT_EXE="$_cand"
            CHROOT_SUBCMD="chroot"
            return 0
        fi
    done
    return 1
}

run_chroot() {
    # Clean Android/Termux env vars (LD_PRELOAD, LD_LIBRARY_PATH, etc.) so glibc binaries work.
    # Always invoke absolute CHROOT_EXE because env -i sets Linux PATH before exec.
    if [ -n "$CHROOT_SUBCMD" ]; then
        env -i \
            HOME=/root \
            TERM="${TERM:-xterm-256color}" \
            PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
            LANG=C.UTF-8 \
            DEBIAN_FRONTEND=noninteractive \
            "$CHROOT_EXE" "$CHROOT_SUBCMD" "$CHROOT_DIR" "$@"
    else
        env -i \
            HOME=/root \
            TERM="${TERM:-xterm-256color}" \
            PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
            LANG=C.UTF-8 \
            DEBIAN_FRONTEND=noninteractive \
            "$CHROOT_EXE" "$CHROOT_DIR" "$@"
    fi
}

download_file() {
    _url="$1"
    _out="$2"
    if command -v curl >/dev/null 2>&1; then
        curl -fL --retry 3 -o "$_out" "$_url"
    elif command -v wget >/dev/null 2>&1; then
        wget -O "$_out" "$_url"
    else
        die "Neither curl nor wget found. Download the Ubuntu 24.04 ARM64 base tarball manually and pass ROOTFS_TARBALL=/path/to/file.tar.gz"
    fi
}

extract_tar_gz() {
    _archive="$1"
    _dest="$2"
    if tar --numeric-owner -xzf "$_archive" -C "$_dest" 2>/dev/null; then
        return 0
    fi
    tar -xzf "$_archive" -C "$_dest"
}

mount_chroot_fs() {
    MOUNTS_ACTIVE=1
    mkdir -p "$CHROOT_DIR/proc" "$CHROOT_DIR/sys" "$CHROOT_DIR/dev" \
             "$CHROOT_DIR/dev/pts" "$CHROOT_DIR/dev/shm" "$CHROOT_DIR/mnt/ios-work"

    if ! is_mounted "$CHROOT_DIR/proc"; then
        mount -t proc proc "$CHROOT_DIR/proc"
    fi
    if ! is_mounted "$CHROOT_DIR/sys"; then
        mount -t sysfs sysfs "$CHROOT_DIR/sys"
    fi
    if ! is_mounted "$CHROOT_DIR/dev"; then
        mount --bind /dev "$CHROOT_DIR/dev"
    fi
    if ! is_mounted "$CHROOT_DIR/dev/pts"; then
        mount --bind /dev/pts "$CHROOT_DIR/dev/pts" 2>/dev/null \
            || mount -t devpts devpts "$CHROOT_DIR/dev/pts"
    fi
    if ! is_mounted "$CHROOT_DIR/dev/shm"; then
        mount -t tmpfs -o size=64M,mode=1777 tmpfs "$CHROOT_DIR/dev/shm" 2>/dev/null || true
    fi
}

# --- Preflight checks ---

if [ "$(id -u)" -ne 0 ]; then
    die "Root required. Run via SukiSU-Nova: su -c \"sh $0 [path/to/inferno-qemu-linux-arm64.tar.gz]\""
fi

ARCH="$(uname -m)"
if [ "$ARCH" != "aarch64" ] && [ "$ARCH" != "arm64" ] && [ "${ALLOW_NON_ARM64:-0}" != "1" ]; then
    die "Expected ARM64 host (aarch64), got '$ARCH'. Set ALLOW_NON_ARM64=1 to override."
fi

case "$CHROOT_DIR" in
    ""|"/"|"/data"|"/data/local"|"/storage/"*|"/sdcard/"*)
        die "Refusing unsafe or non-POSIX CHROOT_DIR='$CHROOT_DIR'. Use internal ext4/f2fs path such as /data/local/ios-chroot."
        ;;
esac

resolve_chroot_bin || die "chroot binary not found (checked chroot, toybox, busybox)."
command -v tar >/dev/null 2>&1 || die "tar not found on host."
command -v mount >/dev/null 2>&1 || die "mount not found on host."
command -v umount >/dev/null 2>&1 || die "umount not found on host."

# Auto-detect inferno-qemu-linux-arm64.tar.gz if not explicitly passed
if [ -z "$INFERNO_TARBALL" ]; then
    for _cand in \
        "$SCRIPT_DIR/../dist/inferno-qemu-linux-arm64.tar.gz" \
        "$SD_CARD_DIR/inferno-qemu-linux-arm64.tar.gz" \
        "/sdcard/Download/inferno-qemu-linux-arm64.tar.gz" \
        "/data/local/tmp/inferno-qemu-linux-arm64.tar.gz"
    do
        if [ -f "$_cand" ]; then
            INFERNO_TARBALL="$_cand"
            break
        fi
    done
fi

if [ -n "$INFERNO_TARBALL" ] && [ ! -f "$INFERNO_TARBALL" ]; then
    die "INFERNO_TARBALL not found: $INFERNO_TARBALL"
fi

# --- Step 1: Provision Ubuntu 24.04 ARM64 minimal rootfs ---

mkdir -p "$CHROOT_DIR" "$TMP_WORK"

if [ ! -f "$CHROOT_DIR/etc/os-release" ] || [ "$FORCE_REINSTALL" = "1" ]; then
    log "[1/4] Setting up minimal Ubuntu 24.04 (noble) ARM64 rootfs in $CHROOT_DIR..."
    _rootfs_file=""
    _expected_sha=""

    if [ -n "$ROOTFS_TARBALL" ]; then
        [ -f "$ROOTFS_TARBALL" ] || die "ROOTFS_TARBALL not found: $ROOTFS_TARBALL"
        _rootfs_file="$ROOTFS_TARBALL"
    elif [ -n "$UBUNTU_BASE_URL" ]; then
        _rootfs_file="$TMP_WORK/ubuntu-base-24.04-arm64.tar.gz"
        log "Downloading Ubuntu rootfs from $UBUNTU_BASE_URL..."
        download_file "$UBUNTU_BASE_URL" "$_rootfs_file"
    else
        _sums_file="$TMP_WORK/SHA256SUMS"
        log "Resolving latest Ubuntu 24.04 ARM64 base tarball from $UBUNTU_BASE_INDEX..."
        download_file "$UBUNTU_BASE_INDEX/SHA256SUMS" "$_sums_file"
        _match_line="$(grep 'ubuntu-base-24\.04.*-base-arm64\.tar\.gz$' "$_sums_file" | tail -n 1 || true)"
        [ -n "$_match_line" ] || die "Could not find ubuntu-base-24.04.*-base-arm64.tar.gz in SHA256SUMS."
        _expected_sha="$(printf '%s\n' "$_match_line" | cut -d' ' -f1)"
        _tar_name="$(printf '%s\n' "$_match_line" | sed 's/^[^ ]* [* ]*//')"
        _rootfs_file="$TMP_WORK/$_tar_name"
        log "Downloading $_tar_name..."
        download_file "$UBUNTU_BASE_INDEX/$_tar_name" "$_rootfs_file"

        if command -v sha256sum >/dev/null 2>&1 && [ -n "$_expected_sha" ]; then
            log "Verifying SHA-256 checksum..."
            _actual_sha="$(sha256sum "$_rootfs_file" | cut -d' ' -f1)"
            if [ "$_actual_sha" != "$_expected_sha" ]; then
                die "SHA-256 mismatch for $_tar_name (expected $_expected_sha, got $_actual_sha)."
            fi
        fi
    fi

    log "Extracting Ubuntu 24.04 ARM64 rootfs..."
    extract_tar_gz "$_rootfs_file" "$CHROOT_DIR"
else
    log "[1/4] Existing rootfs detected in $CHROOT_DIR (set FORCE_REINSTALL=1 to re-extract)."
fi

# --- Step 2: Configure Android-compatible DNS, groups, and APT ---

log "[2/4] Configuring Android chroot networking and APT..."
chmod 1777 "$CHROOT_DIR/tmp" 2>/dev/null || true

rm -f "$CHROOT_DIR/etc/resolv.conf"
: > "$CHROOT_DIR/etc/resolv.conf"
for _ns in $DNS_SERVERS; do
    printf 'nameserver %s\n' "$_ns" >> "$CHROOT_DIR/etc/resolv.conf"
done

if ! grep -q '^127\.0\.0\.1[[:space:]]' "$CHROOT_DIR/etc/hosts" 2>/dev/null; then
    printf '127.0.0.1 localhost\n::1 localhost\n' > "$CHROOT_DIR/etc/hosts"
fi

# Android kernels enforce AID_INET (GID 3003) for network sockets; disable _apt sandboxing.
mkdir -p "$CHROOT_DIR/etc/apt/apt.conf.d"
cat > "$CHROOT_DIR/etc/apt/apt.conf.d/99android-chroot" <<'EOF'
APT::Sandbox::User "root";
Acquire::Languages "none";
EOF

if [ -f "$CHROOT_DIR/etc/group" ]; then
    grep -q ':3003:' "$CHROOT_DIR/etc/group" || printf 'aid_inet:x:3003:root,_apt\n' >> "$CHROOT_DIR/etc/group"
    grep -q ':3004:' "$CHROOT_DIR/etc/group" || printf 'aid_net_raw:x:3004:root\n' >> "$CHROOT_DIR/etc/group"
fi

# --- Step 3: Mount virtual filesystems and install minimal QEMU runtime libs ---

log "[3/4] Mounting /proc, /sys, /dev, /dev/pts and installing Inferno QEMU runtime libraries..."
mount_chroot_fs

run_chroot /bin/sh -eu <<'CHROOT_EOF'
apt-get update -y

PKGS="libpixman-1-0 libslirp0 liblzfse1 libjpeg-turbo8 libusb-1.0-0 liblzo2-2 libsnappy1v5 libssh-4 libzstd1 libgmp10 libncursesw6 libfdt1 zlib1g ca-certificates unzip"
for pair in "libglib2.0-0t64:libglib2.0-0" "libgnutls30t64:libgnutls30" "libpng16-16t64:libpng16-16"; do
    a="${pair%%:*}"
    b="${pair#*:}"
    if apt-cache show "$a" >/dev/null 2>&1; then
        PKGS="$PKGS $a"
    else
        PKGS="$PKGS $b"
    fi
done

# shellcheck disable=SC2086
apt-get install -y --no-install-recommends $PKGS
apt-get clean
rm -rf /var/lib/apt/lists/*
CHROOT_EOF

# --- Step 4: Unpack inferno-qemu-linux-arm64.tar.gz and verify binary ---

log "[4/4] Installing ChefKiss Inferno QEMU (ARM64) into $INFERNO_DIR..."
mkdir -p "$INFERNO_DIR"

if [ -n "$INFERNO_TARBALL" ]; then
    log "Unpacking $INFERNO_TARBALL..."
    extract_tar_gz "$INFERNO_TARBALL" "$INFERNO_DIR"
elif [ ! -x "$INFERNO_DIR/bin/qemu-system-aarch64" ]; then
    die "inferno-qemu-linux-arm64.tar.gz not found. Pass its path as arg 1 or place it on $SD_CARD_DIR/inferno-qemu-linux-arm64.tar.gz"
fi

chmod +x "$INFERNO_DIR/bin/qemu-system-aarch64" "$INFERNO_DIR/bin/qemu-img" 2>/dev/null || true

# Sync latest repo boot/prepare scripts if present alongside this script
for _helper in boot_ios14_vnc.sh prepare_ios14.sh; do
    if [ -f "$SCRIPT_DIR/$_helper" ]; then
        cp -f "$SCRIPT_DIR/$_helper" "$INFERNO_DIR/$_helper"
        chmod +x "$INFERNO_DIR/$_helper"
    fi
done

log "Verifying qemu-system-aarch64 and t8030 machine inside chroot..."
run_chroot /bin/sh -eu <<'VERIFY_EOF'
export LD_LIBRARY_PATH="/opt/inferno/lib"
if ldd /opt/inferno/bin/qemu-system-aarch64 | grep -q 'not found'; then
    ldd /opt/inferno/bin/qemu-system-aarch64 | grep 'not found' >&2
    exit 1
fi
/opt/inferno/bin/qemu-system-aarch64 --version
/opt/inferno/bin/qemu-system-aarch64 -M help | grep -i t8030
VERIFY_EOF

log "Setup complete! Chroot ready at $CHROOT_DIR."
log "Next: su -c \"sh $SCRIPT_DIR/a05m_run_ios.sh $SD_CARD_DIR/ios14-work\""
