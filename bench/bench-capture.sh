#!/usr/bin/env bash
# Evidence capture for the Round 1 optical-disc bench experiments.
#
# Every step is read-only toward the disc and stops at the access control. The
# script never decrypts, never retains disc content, and refuses to run a disc
# step if a CSS, AACS, BD+, or MakeMKV decryption library or key file is
# present, because a player would then circumvent silently.
#
# Usage:
#   bench-capture.sh env   OUTDIR
#   bench-capture.sh drive OUTDIR SGDEV
#   bench-capture.sh disc  OUTDIR SRDEV KIND LABEL         # KIND: dvd | bd
#   bench-capture.sh play  OUTDIR SRDEV KIND LABEL SECONDS # headless player attempt
#   bench-capture.sh scan  OUTDIR SRDEV LABEL              # no-copy read-error map
#   bench-capture.sh seal  OUTDIR
#
# LABEL is a short slug for the disc, e.g. clear-uhd-collection or dracula-4k.

set -u
export LC_ALL=C

here=$(cd "$(dirname "$0")" && pwd)

die() { printf 'bench-capture: %s\n' "$*" >&2; exit 2; }

# run FILE CMD... : append the command, its output, and its exit status to FILE.
run() {
    local file=$1; shift
    {
        printf '$ %s\n' "$*"
        "$@" 2>&1
        printf '[exit %s]\n\n' "$?"
    } >>"$file"
}

stamp() { date -u +%Y-%m-%dT%H:%M:%SZ; }

decrypt_audit() {
    # Prints any decryption component found; returns 1 if one is present.
    local found=0 hits
    local ldc
    ldc=$(command -v ldconfig || echo /sbin/ldconfig)
    hits=$("$ldc" -p 2>/dev/null | grep -iE 'dvdcss|libaacs|libbdplus|libmmbd' || true)
    if [[ -n $hits ]]; then printf '%s\n' "$hits"; found=1; fi
    # Belt and braces in case the linker cache is stale or unreadable.
    hits=$(find /usr/lib /usr/local/lib /lib -maxdepth 3 \( -iname 'libdvdcss*' -o -iname 'libaacs*' -o -iname 'libbdplus*' -o -iname 'libmmbd*' \) 2>/dev/null || true)
    if [[ -n $hits ]]; then printf 'file: %s\n' $hits; found=1; fi
    local f
    for f in "$HOME/.config/aacs" "$HOME/.config/bdplus" "$HOME/.MakeMKV" \
             /usr/local/lib/libmmbd.so* /usr/lib/libmmbd.so*; do
        if [[ -e $f ]]; then printf 'present: %s\n' "$f"; found=1; fi
    done
    command -v makemkvcon >/dev/null 2>&1 && { echo "present: makemkvcon"; found=1; }
    return $found
}

require_clean() {
    local audit_out
    if ! audit_out=$(decrypt_audit); then
        printf 'bench-capture: refusing disc step; decryption components present:\n%s\n' "$audit_out" >&2
        exit 3
    fi
}

priv() {
    # Run with sudo only if passwordless sudo is available.
    if [[ $(id -u) -eq 0 ]]; then "$@"; elif sudo -n true 2>/dev/null; then sudo -n "$@"; else return 126; fi
}

cmd=${1:-}; shift || true
[[ -n $cmd ]] || die "missing subcommand"
out=${1:-}; shift || true
[[ -n $out ]] || die "missing OUTDIR"
mkdir -p "$out"

case $cmd in
env)
    f=$out/env.txt
    printf 'captured_utc: %s\n\n' "$(stamp)" >"$f"
    run "$f" cat /proc/sys/kernel/hostname
    run "$f" uname -a
    run "$f" cat /etc/os-release
    run "$f" sh -c "lscpu | grep -E 'Model name|Architecture'"
    run "$f" sh -c "if grep -qw sgx /proc/cpuinfo; then grep -o -w 'sgx[a-z_0-9]*' /proc/cpuinfo | sort -u; else echo 'no sgx flag'; fi"
    run "$f" sh -c 'echo "XDG_SESSION_TYPE=${XDG_SESSION_TYPE:-}"; echo "DESKTOP=${XDG_CURRENT_DESKTOP:-}"'
    run "$f" sh -c 'vlc --version 2>/dev/null | head -1; mpv --version 2>/dev/null | head -1; ddrescue --version | head -1; sg_inq --version 2>&1 | head -1; dvd+rw-mediainfo 2>&1 | head -1'
    run "$f" sh -c 'pkg-config --modversion libbluray libdvdread libdvdnav 2>&1'
    {
        echo '$ decryption-component audit'
        if hits=$(decrypt_audit); then echo 'none found'; else printf '%s\n' "$hits"; fi
        echo
    } >>"$f"
    ;;
drive)
    sg=${1:?SGDEV}
    f=$out/drive-$(basename "$sg").txt
    printf 'captured_utc: %s\n\n' "$(stamp)" >"$f"
    run "$f" sg_inq "$sg"
    run "$f" sg_get_config --readonly --brief "$sg"
    run "$f" sg_get_config --readonly "$sg"
    # REPORT KEY, key format 0x08: drive region (RPC) state. No authentication.
    run "$f" sg_raw --readonly -r 8 "$sg" a4 00 00 00 00 00 00 00 00 08 08 00
    ;;
disc)
    sr=${1:?SRDEV}; kind=${2:?KIND}; label=${3:?LABEL}
    require_clean
    d=$out/$label; mkdir -p "$d"; f=$d/disc.txt
    printf 'captured_utc: %s\nlabel: %s\nkind: %s\ndevice: %s\n\n' "$(stamp)" "$label" "$kind" "$sr" >"$f"
    run "$f" lsblk -o NAME,SIZE,FSTYPE,LABEL,UUID,MODEL "$sr"
    run "$f" priv blkid -p -o export "$sr"
    run "$f" dvd+rw-mediainfo "$sr"
    case $kind in
    dvd)
        css=$here/dvd-css-check.sh; [[ -x $css ]] || css=$here/../../dvd-css-check.sh
        run "$f" "$css" --verbose "$sr"
        command -v lsdvd >/dev/null && run "$f" lsdvd -a -s "$sr"
        ;;
    bd)
        # Metadata only: index, playlists, and clip info are not encrypted.
        run "$f" bd_info "$sr"
        run "$f" bd_list_titles -a -l "$sr"
        mnt=$(mktemp -d)
        if priv mount -o ro -t udf "$sr" "$mnt" 2>>"$f"; then
            run "$f" find "$mnt" -printf '%P\t%s\n'
            priv umount "$mnt"
        else
            echo '[udf mount skipped or failed; file listing not captured]' >>"$f"
        fi
        rmdir "$mnt"
        ;;
    *) die "KIND must be dvd or bd" ;;
    esac
    ;;
play)
    sr=${1:?SRDEV}; kind=${2:?KIND}; label=${3:?LABEL}; secs=${4:-20}
    require_clean
    d=$out/$label; mkdir -p "$d"; f=$d/play-vlc.txt
    case $kind in dvd) mrl="dvd://$sr" ;; bd) mrl="bluray://$sr" ;; *) die "KIND must be dvd or bd" ;; esac
    marker=$(mktemp)
    printf 'captured_utc: %s\nmrl: %s\nseconds: %s\n\n' "$(stamp)" "$mrl" "$secs" >"$f"
    run "$f" timeout $((secs + 30)) cvlc -vv --play-and-exit --run-time="$secs" \
        --vout=dummy --aout=dummy --no-metadata-network-access "$mrl"
    # Files written anywhere in $HOME, /tmp, or /var/tmp during the attempt
    # (names and sizes only), excluding this capture directory.
    {
        echo '$ files written during attempt (path size)'
        find "$HOME" /tmp /var/tmp -xdev -type f -newer "$marker" \
            -not -path "$(realpath "$out")/*" -printf '%p %s\n' 2>/dev/null
        echo
    } >>"$f"
    rm -f "$marker"
    ;;
scan)
    sr=${1:?SRDEV}; label=${2:?LABEL}
    d=$out/$label; mkdir -p "$d"
    # Reads every sector once and discards the data; only the error map is kept.
    run "$d/scan.txt" ddrescue -n -f -b 2048 "$sr" /dev/null "$d/ddrescue.map"
    command -v ddrescuelog >/dev/null && run "$d/scan.txt" ddrescuelog -t "$d/ddrescue.map"
    ;;
seal)
    (cd "$out" && find . -type f ! -name SHA256SUMS -print0 | sort -z | xargs -0 sha256sum >SHA256SUMS)
    echo "sealed $(wc -l <"$out/SHA256SUMS") files in $out/SHA256SUMS"
    ;;
*) die "unknown subcommand: $cmd" ;;
esac
