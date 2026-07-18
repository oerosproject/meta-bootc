#!/bin/sh
# Boot a bootc disk image in QEMU with UEFI (OVMF) firmware.
#
# Usage: run-bootc-qemu.sh [image] [extra runqemu args...]
#   image defaults to bootc-image-base
#
# Must be run from an initialized bitbake environment (source
# .../build/init-build-env first). Add 'slirp' to run without root
# networking privileges.

set -eu

IMAGE="${1:-bootc-image-base}"
[ $# -gt 0 ] && shift

if ! command -v runqemu >/dev/null 2>&1; then
    echo "runqemu not found - source the build environment first" >&2
    exit 1
fi

exec runqemu "$IMAGE" wic ovmf nographic "$@"
