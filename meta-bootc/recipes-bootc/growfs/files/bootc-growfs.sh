#!/bin/sh
# Grow the partition backing the ostree sysroot -- and its ext4
# filesystem -- to fill the physical disk, online, on every boot.
# Idempotent: exits quietly when there is nothing meaningful to grow,
# so it is safe (and cheap) to run unconditionally.
#
# Why not systemd-repart: libfdisk-based GPT writers (repart, sfdisk's
# own full-label write) regenerate sector 0 as a plain protective MBR.
# On Raspberry Pi machines the wic image is gpt-hybrid and the boot ROM
# locates the firmware FAT partition through the hybrid MBR entry --
# losing it makes the board unbootable. This script backs up sector 0
# before rewriting the GPT and restores the four MBR partition slots
# afterward (a no-op rewrite of the protective MBR on plain-GPT
# machines like qemux86-64). The procedure was first proven by hand on
# physical RPi5 hardware (2026-07-19) before being packaged here.
#
# BusyBox-compatible: no dd conv=, no pkill, head -n only.
set -eu

log() { echo "bootc-growfs: $*"; }

# Physical device backing the sysroot: prefer /sysroot (the physical
# root under an ostree deployment), fall back to / for non-ostree use.
src=$(awk '$2 == "/sysroot" { print $1; exit }' /proc/mounts)
[ -n "$src" ] || src=$(awk '$2 == "/" { print $1; exit }' /proc/mounts)
fstype=$(awk -v s="$src" '$1 == s { print $3; exit }' /proc/mounts)

part=$(readlink -f "$src")
pname=${part#/dev/}
if [ ! -e "/sys/class/block/$pname/partition" ]; then
    log "$part is not a partition, nothing to do"
    exit 0
fi
if [ "$fstype" != "ext4" ]; then
    log "$part is $fstype, only ext4 is handled, nothing to do"
    exit 0
fi

diskname=$(basename "$(readlink -f "/sys/class/block/$pname/..")")
disk=/dev/$diskname

disk_size=$(cat "/sys/block/$diskname/size")
start=$(cat "/sys/class/block/$pname/start")
size=$(cat "/sys/class/block/$pname/size")
part_end=$((start + size))

# Only the last partition on the disk can grow in place.
for f in /sys/block/"$diskname"/"$diskname"*/start; do
    [ -e "$f" ] || continue
    other=$(cat "$f")
    if [ "$other" -gt "$start" ]; then
        log "a partition starts after $part, cannot grow, nothing to do"
        exit 0
    fi
done

# Skip when the gain is under 64 MiB (131072 sectors): covers both the
# already-grown case and images flashed to right-sized media. The GPT
# backup header at the disk end accounts for a few of those sectors.
free=$((disk_size - part_end))
if [ "$free" -lt 131072 ]; then
    log "only $free spare sectors on $disk, nothing to do"
    exit 0
fi

tmp=$(mktemp -d /run/bootc-growfs.XXXXXX)
trap 'rm -rf "$tmp"' EXIT

log "growing $part into $free spare sectors on $disk"

# Backups first: sector 0 (MBR -- possibly hybrid) and the full table.
dd if="$disk" of="$tmp/sector0" bs=512 count=1 2>/dev/null
sfdisk -d "$disk" > "$tmp/pt.orig"

if ! grep -q '^label: gpt' "$tmp/pt.orig"; then
    log "$disk is not GPT, nothing to do"
    exit 0
fi

# New table: drop last-lba so sfdisk recalculates the usable range for
# the real device (this also re-places the misplaced backup GPT header
# at the true end of the disk), and drop our partition's size= so it
# extends as far as possible. UUIDs, type GUIDs, names and label-id are
# all preserved verbatim from the dump.
sed -e '/^last-lba:/d' \
    -e "s|^\\($part :.*\\) size=[ 0-9]*, |\\1 |" \
    "$tmp/pt.orig" > "$tmp/pt.new"

if grep -q '^last-lba' "$tmp/pt.new"; then
    log "ERROR: last-lba still present in edited table, aborting"
    exit 1
fi
if grep -q "^$part .*size=" "$tmp/pt.new"; then
    log "ERROR: size= still present for $part in edited table, aborting"
    exit 1
fi

sfdisk --no-reread --force --wipe never --wipe-partitions never \
    "$disk" < "$tmp/pt.new" >/dev/null

# Restore the four MBR partition slots (bytes 446-509) clobbered by the
# GPT write; on RPi this is the hybrid MBR the boot ROM depends on.
dd if="$tmp/sector0" of="$disk" bs=1 skip=446 seek=446 count=64 2>/dev/null

partx -u "$disk"
resize2fs "$part"

log "grown: $(df -h / | awk 'NR == 2 { print $2, "total,", $4, "available" }')"
