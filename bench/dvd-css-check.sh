#!/usr/bin/env bash
# Detect CSS on a physical DVD under Linux.
#
# Normal stdout is exactly one of:
#   CSS
#   NO CSS
#
# Errors and optional diagnostics go to stderr. A successful classification
# exits 0; an inconclusive or invalid invocation exits 2.

set -u
set -o pipefail

export LC_ALL=C

program_name=${0##*/}
verbose=0
deep_probe=0
device=""

usage() {
    cat >&2 <<EOF
Usage: $program_name [--verbose] [--deep] [DEVICE]

Detect CSS on a physical DVD. DEVICE defaults to /dev/dvd, then /dev/sr0.

  -v, --verbose  explain each check on stderr
  -d, --deep     read the entire disc as an additional, potentially slow check
  -h, --help     show this help

Examples:
  $program_name
  $program_name --verbose /dev/sr0
  sudo $program_name --deep /dev/sr0
EOF
}

log() {
    if (( verbose )); then
        printf '%s: %s\n' "$program_name" "$*" >&2
    fi
}

die() {
    printf '%s: %s\n' "$program_name" "$*" >&2
    exit 2
}

while (( $# > 0 )); do
    case $1 in
        -v|--verbose)
            verbose=1
            ;;
        -d|--deep)
            deep_probe=1
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        --)
            shift
            if (( $# > 1 )); then
                usage
                exit 2
            fi
            if (( $# == 1 )); then
                device=$1
            fi
            break
            ;;
        -*)
            usage
            exit 2
            ;;
        *)
            if [[ -n $device ]]; then
                usage
                exit 2
            fi
            device=$1
            ;;
    esac
    shift
done

if [[ -z $device ]]; then
    if [[ -e /dev/dvd ]]; then
        device=/dev/dvd
    elif [[ -e /dev/sr0 ]]; then
        device=/dev/sr0
    else
        die "no DVD drive found; pass its device path, such as /dev/sr0"
    fi
fi

resolved_device=$(readlink -f -- "$device" 2>/dev/null) ||
    die "cannot resolve device: $device"
device=$resolved_device

[[ -b $device ]] || die "not a block device: $device"
[[ -r $device ]] || die "cannot read $device; retry with sudo or fix device permissions"

log "device: $device"

# Evidence levels. The copyright-structure probes are authoritative. The
# remaining probes are corroboration and fallbacks for unusual drives.
primary_css=0
primary_no_css=0
strong_css=0
strong_no_css=0
weak_css=0
weak_no_css=0
missing_css_support_notice=0
metadata_readable=0

# Check 1: Linux DVD_READ_STRUCT ioctl. It reads the copyright descriptor from
# the lead-in and does not request a disc key or authenticate CSS. CPST 0 means
# unprotected; CPST 1 means CSS/CPPM (CSS for a DVD-Video title).
if command -v python3 >/dev/null 2>&1; then
    ioctl_result=$(python3 - "$device" 2>&1 <<'PY'
import fcntl
import os
import sys

DVD_READ_STRUCT = 0x5390
DVD_STRUCT_COPYRIGHT = 0x01

device = sys.argv[1]
descriptor = bytearray(2056)  # sizeof(dvd_struct) on Linux UAPI
descriptor[0] = DVD_STRUCT_COPYRIGHT
descriptor[1] = 0             # layer 0

try:
    fd = os.open(device, os.O_RDONLY | os.O_NONBLOCK)
    try:
        fcntl.ioctl(fd, DVD_READ_STRUCT, descriptor, True)
    finally:
        os.close(fd)
except OSError as exc:
    detail = exc.strerror or str(exc)
    print(f"ERROR:{exc.errno}:{detail}")
    raise SystemExit(1)

cpst = descriptor[2]
if cpst == 0:
    print("NO_CSS")
elif cpst == 1:
    print("CSS")
else:
    print(f"OTHER:{cpst}")
PY
    )
    ioctl_status=$?

    if (( ioctl_status == 0 )); then
        case $ioctl_result in
            CSS)
                primary_css=$((primary_css + 1))
                log "DVD_READ_STRUCT: CPST=1 (CSS/CPPM)"
                ;;
            NO_CSS)
                primary_no_css=$((primary_no_css + 1))
                log "DVD_READ_STRUCT: CPST=0 (not protected)"
                ;;
            OTHER:*)
                log "DVD_READ_STRUCT: unsupported CPST value ${ioctl_result#OTHER:}"
                ;;
        esac
    else
        log "DVD_READ_STRUCT ioctl unavailable: ${ioctl_result#ERROR:}"
    fi
else
    log "DVD_READ_STRUCT ioctl skipped: python3 is not installed"
fi

# Check 2: issue the same standardized READ DVD STRUCTURE request directly over
# SCSI when sg_raw is installed. This is an independent path through the drive.
if command -v sg_raw >/dev/null 2>&1 && command -v od >/dev/null 2>&1; then
    sg_reply=$(mktemp -t dvd-css-check.XXXXXX) || die "cannot create temporary file"
    trap 'unlink -- "$sg_reply" 2>/dev/null || true' EXIT

    # 0xAD = READ DVD STRUCTURE; format 0x01 = copyright information;
    # allocation length = 8 bytes. This is a read-only command.
    sg_error=$(timeout 10s sg_raw --readonly --request=8 --outfile="$sg_reply" \
        "$device" ad 00 00 00 00 00 00 01 00 08 00 00 2>&1 >/dev/null)
    sg_status=$?

    if (( sg_status == 0 )) && [[ -s $sg_reply ]]; then
        sg_cpst=$(od -An -tu1 -j4 -N1 "$sg_reply" 2>/dev/null | tr -d '[:space:]')
        case $sg_cpst in
            0)
                primary_no_css=$((primary_no_css + 1))
                log "SCSI READ DVD STRUCTURE: CPST=0 (not protected)"
                ;;
            1)
                primary_css=$((primary_css + 1))
                log "SCSI READ DVD STRUCTURE: CPST=1 (CSS/CPPM)"
                ;;
            '')
                log "SCSI READ DVD STRUCTURE returned no CPST byte"
                ;;
            *)
                log "SCSI READ DVD STRUCTURE: unsupported CPST value $sg_cpst"
                ;;
        esac
    else
        log "SCSI READ DVD STRUCTURE unavailable (status $sg_status${sg_error:+: $sg_error})"
    fi

    unlink -- "$sg_reply"
    trap - EXIT
else
    log "SCSI copyright probe skipped: sg_raw is not installed"
fi

libdvdcss_present() {
    local candidate directory ldconfig_output
    local -a library_directories=()

    if command -v pacman >/dev/null 2>&1 &&
        pacman -Qq libdvdcss >/dev/null 2>&1; then
        return 0
    fi

    if command -v ldconfig >/dev/null 2>&1; then
        ldconfig_output=$(ldconfig -p 2>/dev/null)
        if grep -qE 'libdvdcss[.]so' <<<"$ldconfig_output"; then
            return 0
        fi
    fi

    for candidate in /usr/lib/libdvdcss.so* /usr/local/lib/libdvdcss.so*; do
        [[ -e $candidate ]] && return 0
    done

    if [[ -n ${LD_LIBRARY_PATH:-} ]]; then
        IFS=: read -r -a library_directories <<<"$LD_LIBRARY_PATH"
        for directory in "${library_directories[@]}"; do
            [[ -n $directory ]] || continue
            for candidate in "$directory"/libdvdcss.so*; do
                [[ -e $candidate ]] && return 0
            done
        done
    fi

    return 1
}

# Check 3: libdvdread-based tools can expose CSS-specific diagnostics. Skip
# them when libdvdcss is present so this detector does not deliberately request
# or crack title keys merely to identify the protection flag.
if libdvdcss_present; then
    log "libdvdread diagnostic probes skipped because libdvdcss is installed"
else
    for dvd_tool in dvdbackup lsdvd; do
        command -v "$dvd_tool" >/dev/null 2>&1 || {
            log "$dvd_tool diagnostic probe skipped: command not installed"
            continue
        }

        if [[ $dvd_tool == dvdbackup ]]; then
            dvd_output=$(timeout 20s dvdbackup -i "$device" -I 2>&1 </dev/null)
        else
            dvd_output=$(timeout 20s lsdvd "$device" 2>&1 </dev/null)
        fi
        dvd_status=$?

        if grep -Eqi \
            'Attempting to retrieve all CSS keys|Get key for .*[.]VOB|Error cracking CSS key|CSS authentication' \
            <<<"$dvd_output"; then
            strong_css=$((strong_css + 1))
            log "$dvd_tool: CSS-specific key/authentication diagnostic found"
        elif grep -Eqi \
            'Encrypted DVD support unavailable|No css library available' \
            <<<"$dvd_output"; then
            missing_css_support_notice=$((missing_css_support_notice + 1))
            log "$dvd_tool: encrypted-DVD support warning found (corroboration only)"
        elif (( dvd_status == 0 )); then
            weak_no_css=$((weak_no_css + 1))
            log "$dvd_tool: disc structure read without a CSS diagnostic"
        else
            log "$dvd_tool: inconclusive (status $dvd_status)"
        fi
    done
fi

# Check 4: make a small raw read. CSS read protection commonly rejects title
# sectors before authentication. Read errors are only weak evidence because a
# scratched disc or bad drive can produce the same symptom.
if dd if="$device" of=/dev/null bs=2048 count=256 status=none 2>/dev/null; then
    metadata_readable=1
    log "raw metadata-area read: success"
else
    log "raw metadata-area read: failed"
fi

if dd if="$device" of=/dev/null bs=2048 count=32768 status=none 2>/dev/null; then
    weak_no_css=$((weak_no_css + 1))
    log "raw first-64-MiB read: success"
elif (( metadata_readable )); then
    weak_css=$((weak_css + 1))
    log "raw first-64-MiB read: failed after readable metadata (weak CSS signal)"
else
    log "raw first-64-MiB read: failed (could be media or drive failure)"
fi

# Check 5: if the disc is already mounted, try a few MiB from a title VOB.
# The kernel filesystem path does not use libdvdcss.
if command -v findmnt >/dev/null 2>&1; then
    mountpoint=$(findmnt -rn -S "$device" -o TARGET 2>/dev/null)
    mountpoint=${mountpoint%%$'\n'*}
    if [[ -n $mountpoint && -d $mountpoint ]]; then
        vob_file=$(find "$mountpoint" -maxdepth 3 -type f \
            \( -iname 'VTS_*_1.VOB' -o -iname 'VIDEO_TS.VOB' \) \
            -print -quit 2>/dev/null)
        if [[ -n $vob_file ]]; then
            if dd if="$vob_file" of=/dev/null bs=2048 count=2048 status=none 2>/dev/null; then
                weak_no_css=$((weak_no_css + 1))
                log "mounted VOB read: success"
            elif (( metadata_readable )); then
                weak_css=$((weak_css + 1))
                log "mounted VOB read: failed (weak CSS signal)"
            else
                log "mounted VOB read: failed (media condition unknown)"
            fi
        else
            log "mounted VOB probe skipped: no title VOB found"
        fi
    else
        log "mounted VOB probe skipped: disc is not mounted"
    fi
fi

# Optional check 6: a complete unauthenticated raw read is useful negative
# evidence, but can take many minutes. The authoritative CPST flag still wins.
if (( deep_probe )); then
    log "deep raw read started; this may take several minutes"
    if (( verbose )); then
        dd_status=progress
    else
        dd_status=none
    fi

    if dd if="$device" of=/dev/null bs=2048 iflag=fullblock status="$dd_status"; then
        strong_no_css=$((strong_no_css + 1))
        log "deep raw read: complete"
    elif (( metadata_readable )); then
        weak_css=$((weak_css + 1))
        log "deep raw read: failed after readable metadata"
    else
        log "deep raw read: failed (could be media or drive failure)"
    fi
fi

# Decision order: any authoritative CSS flag wins. A CSS-specific key/auth
# message is next. An authoritative CPST=0 wins over weak read-error evidence.
# Without a copyright descriptor, require corroboration before saying CSS and
# multiple successful checks before saying NO CSS.
if (( primary_css > 0 )); then
    if (( primary_no_css > 0 )); then
        log "warning: copyright-structure probes disagreed; choosing CSS conservatively"
    fi
    printf 'CSS\n'
    exit 0
fi

if (( strong_css > 0 )); then
    log "classification based on CSS-specific libdvdread diagnostics"
    printf 'CSS\n'
    exit 0
fi

if (( primary_no_css > 0 )); then
    printf 'NO CSS\n'
    exit 0
fi

if (( missing_css_support_notice > 0 && weak_css > 0 )); then
    log "classification based on encrypted-DVD warning plus raw-read failure"
    printf 'CSS\n'
    exit 0
fi

if (( weak_css >= 2 )); then
    log "classification based on multiple independent read failures"
    printf 'CSS\n'
    exit 0
fi

if (( strong_no_css > 0 || weak_no_css >= 2 )); then
    log "classification based on successful raw/structure reads"
    printf 'NO CSS\n'
    exit 0
fi

die "inconclusive; install python (recommended) or sg3_utils, then retry with --verbose"
