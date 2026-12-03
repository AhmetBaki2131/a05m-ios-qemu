#!/usr/bin/env sh
set -eu

# Run ChefKiss Inferno QEMU (iOS 14 / t8030) inside the Galaxy A05 ARM64 Ubuntu chroot.
# Tuned for Galaxy A05 (SM-A055F, 4 GB RAM, SukiSU-Nova root):
#   - Default IOS_RAM=2G (avoids Android LMKD OOM kills on 4 GB devices)
#   - Default VNC on 127.0.0.1:5900 (display 127.0.0.1:0) for local AVNC / RealVNC
#   - Clean teardown trap unmounts all chroot filesystems on exit/Ctrl+C/SIGTERM
#
# Usage:
#   su -c "sh scripts/a05m_run_ios.sh [/storage/FA64-191F/ios14-work] [extra boot_ios14_vnc.sh args...]"
#
# Key environment overrides:
#   CHROOT_DIR       Ubuntu 24.04 ARM64 chroot path (default: /data/local/ios-chroot)
#   IOS_WORK_HOST    Host directory holding iOS 14 extracted files / NVMe image
#   IOS_RAM          Guest RAM size (default: 2G)
#   IOS_SMP          Guest vCPU count (default: 4)
#   VNC_DISPLAY      QEMU VNC bind address:display (default: 127.0.0.1:0 -> TCP 5900)
#   BOOT_SCRIPT_HOST Host path to boot_ios14_vnc.sh (synced into chroot if present)

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
CHROOT_DIR="${CHROOT_DIR:-/data/local/ios-chroot}"
CHROOT_DIR="${CHROOT_DIR%/}"
INFERNO_SUBDIR="/opt/inferno"
INFERNO_DIR="${CHROOT_DIR}${INFERNO_SUBDIR}"
SD_CARD_DIR="${SD_CARD_DIR:-/storage/FA64-191F}"
SD_CARD_DIR="${SD_CARD_DIR%/}"

if [ $# -ge 1 ]; then
    IOS_WORK_HOST="$1"
    shift
else
    IOS_WORK_HOST="${IOS_WORK_HOST:-}"
fi
IOS_WORK_HOST="${IOS_WORK_HOST%/}"

IOS_RAM="${IOS_RAM:-2G}"
IOS_SMP="${IOS_SMP:-4}"
VNC_DISPLAY="${VNC_DISPLAY:-127.0.0.1:0}"
BOOT_SCRIPT_HOST="${BOOT_SCRIPT_HOST:-$SCRIPT_DIR/boot_ios14_vnc.sh}"
WORK_IN_CHROOT="/mnt/ios-work"
MOUNTS_ACTIVE=0
CLEANED_UP=0

log() {
    printf '[a05m-run] %s\n' "$*"
}

die() {
    printf '[a05m-run] ERROR: %s\n' "$*" >&2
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
        log "Tearing down chroot mounts..."
        unmount_one "${CHROOT_DIR}${WORK_IN_CHROOT}"
        unmount_one "$CHROOT_DIR/dev/shm"
        unmount_one "$CHROOT_DIR/dev/pts"
        unmount_one "$CHROOT_DIR/dev"
        unmount_one "$CHROOT_DIR/sys"
        unmount_one "$CHROOT_DIR/proc"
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

check_vfat_warning() {
    _path="$1"
    [ -r /proc/mounts ] || return 0
    while IFS=' ' read -r _dev _mp _fstype _rest; do
        case "$_path" in
            "$_mp"|"$_mp"/*)
                if [ "$_fstype" = "vfat" ] || [ "$_fstype" = "msdos" ]; then
                    log "WARNING: $_path is on $_fstype (4 GB max file size). Use exFAT or /data/local for large NVMe images."
                    return 0
                fi
                ;;
        esac
    done < /proc/mounts
}

mount_chroot_fs() {
    MOUNTS_ACTIVE=1
    mkdir -p "$CHROOT_DIR/proc" "$CHROOT_DIR/sys" "$CHROOT_DIR/dev" \
             "$CHROOT_DIR/dev/pts" "$CHROOT_DIR/dev/shm" "${CHROOT_DIR}${WORK_IN_CHROOT}"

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
    if ! is_mounted "${CHROOT_DIR}${WORK_IN_CHROOT}"; then
        mount --bind "$IOS_WORK_HOST" "${CHROOT_DIR}${WORK_IN_CHROOT}"
    fi
}

# --- Preflight checks ---

if [ "$(id -u)" -ne 0 ]; then
    die "Root required. Run via SukiSU-Nova: su -c \"sh $0 [ios14-work-dir]\""
fi

case "$CHROOT_DIR" in
    ""|"/"|"/data"|"/data/local")
        die "Refusing unsafe CHROOT_DIR='$CHROOT_DIR'."
        ;;
esac

[ -x "$INFERNO_DIR/bin/qemu-system-aarch64" ] \
    || die "Inferno QEMU not found at $INFERNO_DIR/bin/qemu-system-aarch64. Run scripts/a05m_setup_chroot.sh first."

resolve_chroot_bin || die "chroot binary not found (checked chroot, toybox, busybox)."
command -v mount >/dev/null 2>&1 || die "mount not found on host."
command -v umount >/dev/null 2>&1 || die "umount not found on host."

# Auto-detect iOS work directory if not specified
if [ -z "$IOS_WORK_HOST" ]; then
    for _cand in "$SD_CARD_DIR/ios14-work" "/data/local/ios14-work" "/sdcard/ios14-work"; do
        if [ -d "$_cand" ]; then
            IOS_WORK_HOST="$_cand"
            break
        fi
    done
fi

[ -n "$IOS_WORK_HOST" ] && [ -d "$IOS_WORK_HOST" ] \
    || die "iOS work directory not found (${IOS_WORK_HOST:-unset}). Pass it as arg 1, e.g.: $SD_CARD_DIR/ios14-work"

check_vfat_warning "$IOS_WORK_HOST"

# Sync updated boot_ios14_vnc.sh from repo if available
if [ -f "$BOOT_SCRIPT_HOST" ]; then
    cp -f "$BOOT_SCRIPT_HOST" "$INFERNO_DIR/boot_ios14_vnc.sh"
    chmod +x "$INFERNO_DIR/boot_ios14_vnc.sh"
fi

[ -f "$INFERNO_DIR/boot_ios14_vnc.sh" ] \
    || die "boot_ios14_vnc.sh not found in $INFERNO_DIR or $BOOT_SCRIPT_HOST."

# --- Mount filesystems and launch iOS inside chroot ---

mount_chroot_fs

log "Chroot:   $CHROOT_DIR"
log "Work dir: $IOS_WORK_HOST -> $WORK_IN_CHROOT"
log "Resources: IOS_RAM=$IOS_RAM | IOS_SMP=$IOS_SMP"
log "VNC:      $VNC_DISPLAY (connect AVNC / RealVNC on this phone to 127.0.0.1:5900)"

# Build clean chroot invocation forwarding optional iOS boot overrides only when set.
# Always invoke absolute CHROOT_EXE because env -i sets Linux PATH before exec.
run_in_chroot() {
    if [ -n "$CHROOT_SUBCMD" ]; then
        env -i \
            HOME=/root \
            TERM="${TERM:-xterm-256color}" \
            PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
            LANG=C.UTF-8 \
            QEMU_BIN="${INFERNO_SUBDIR}/bin/qemu-system-aarch64" \
            LD_LIBRARY_PATH="${INFERNO_SUBDIR}/lib" \
            IOS_RAM="$IOS_RAM" \
            IOS_SMP="$IOS_SMP" \
            VNC_DISPLAY="$VNC_DISPLAY" \
            ${BOOT_MODE:+"BOOT_MODE=$BOOT_MODE"} \
            ${KERNEL:+"KERNEL=$KERNEL"} \
            ${DTB:+"DTB=$DTB"} \
            ${TRUSTCACHE:+"TRUSTCACHE=$TRUSTCACHE"} \
            ${TICKET:+"TICKET=$TICKET"} \
            ${SEP_FW:+"SEP_FW=$SEP_FW"} \
            ${SEP_ROM:+"SEP_ROM=$SEP_ROM"} \
            ${INITRD:+"INITRD=$INITRD"} \
            ${NVME_IMG:+"NVME_IMG=$NVME_IMG"} \
            ${BOOT_ARGS:+"BOOT_ARGS=$BOOT_ARGS"} \
            "$CHROOT_EXE" "$CHROOT_SUBCMD" "$CHROOT_DIR" /usr/bin/env bash "${INFERNO_SUBDIR}/boot_ios14_vnc.sh" "$WORK_IN_CHROOT" "$@"
    else
        env -i \
            HOME=/root \
            TERM="${TERM:-xterm-256color}" \
            PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
            LANG=C.UTF-8 \
            QEMU_BIN="${INFERNO_SUBDIR}/bin/qemu-system-aarch64" \
            LD_LIBRARY_PATH="${INFERNO_SUBDIR}/lib" \
            IOS_RAM="$IOS_RAM" \
            IOS_SMP="$IOS_SMP" \
            VNC_DISPLAY="$VNC_DISPLAY" \
            ${BOOT_MODE:+"BOOT_MODE=$BOOT_MODE"} \
            ${KERNEL:+"KERNEL=$KERNEL"} \
            ${DTB:+"DTB=$DTB"} \
            ${TRUSTCACHE:+"TRUSTCACHE=$TRUSTCACHE"} \
            ${TICKET:+"TICKET=$TICKET"} \
            ${SEP_FW:+"SEP_FW=$SEP_FW"} \
            ${SEP_ROM:+"SEP_ROM=$SEP_ROM"} \
            ${INITRD:+"INITRD=$INITRD"} \
            ${NVME_IMG:+"NVME_IMG=$NVME_IMG"} \
            ${BOOT_ARGS:+"BOOT_ARGS=$BOOT_ARGS"} \
            "$CHROOT_EXE" "$CHROOT_DIR" /usr/bin/env bash "${INFERNO_SUBDIR}/boot_ios14_vnc.sh" "$WORK_IN_CHROOT" "$@"
    fi
}

rc=0
run_in_chroot "$@" || rc=$?
exit "$rc"
