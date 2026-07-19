#!/bin/sh
# Push the latest bootc-image-base OCI artifact to the lab dev registry.
#
# Usage: scripts/bootc-push.sh <machine> [image-name]
#   e.g. scripts/bootc-push.sh raspberrypi5
#
# REGISTRY (host:port of the plain-HTTP dev registry) comes from the
# environment if already set, otherwise from rpi-lab.conf at the repo root
# (git-ignored, host-specific; see SPEC.md §9 for the template).
set -eu

MACHINE=${1:?usage: bootc-push.sh <machine> [image-name]}
IMAGE=${2:-bootc-image-base}

REPO_ROOT=$(cd "$(dirname "$0")/.." && pwd)

if [ -z "${REGISTRY:-}" ] && [ -f "$REPO_ROOT/rpi-lab.conf" ]; then
    . "$REPO_ROOT/rpi-lab.conf"
fi
: "${REGISTRY:?REGISTRY not set (export it, or set it in rpi-lab.conf)}"

DEPLOY_DIR="$REPO_ROOT/build/bootc-${MACHINE}/build/tmp/deploy/images/${MACHINE}"
SRC="oci:${DEPLOY_DIR}/${IMAGE}-latest-oci:latest"
DST="docker://${REGISTRY}/${IMAGE}:latest"

if [ ! -e "${DEPLOY_DIR}/${IMAGE}-latest-oci" ]; then
    echo "bootc-push: no OCI artifact at ${DEPLOY_DIR}/${IMAGE}-latest-oci -- build first" >&2
    exit 1
fi

echo "Pushing $SRC -> $DST"
skopeo copy --dest-tls-verify=false "$SRC" "$DST"
