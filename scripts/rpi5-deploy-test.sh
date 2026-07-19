#!/bin/bash
# Unattended RPi5 build -> push -> upgrade -> reboot -> verify -> test loop
# (bash, not sh: oe-init-build-env uses BASH_SOURCE internally)
# (SPEC.md §9 M11, CLAUDE.md).
#
# Usage: scripts/rpi5-deploy-test.sh
#
# Reads rpi-lab.conf (repo root, git-ignored) for REGISTRY, RPI5_HOST,
# RPI5_SERIAL_DEV, RPI5_POWER_OFF_CMD/RPI5_POWER_ON_CMD (power-cycle hook
# for hang recovery, optional), and RPI5_STATIC_IFACE/RPI5_STATIC_CIDR
# (only for a no-DHCP direct-link rig like this one, where the board's IP
# must be reassigned over serial after every reboot -- leave both unset
# for a rig with persistent addressing).
#
# On failure: saves a timestamped copy of the serial log, attempts
# 'bootc rollback' over ssh to restore the board, and exits non-zero.
set -eu

REPO_ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$REPO_ROOT"

[ -f rpi-lab.conf ] && . ./rpi-lab.conf
: "${REGISTRY:?set REGISTRY in rpi-lab.conf}"
: "${RPI5_HOST:?set RPI5_HOST in rpi-lab.conf}"
: "${RPI5_SERIAL_DEV:?set RPI5_SERIAL_DEV in rpi-lab.conf}"

PI_HOST=$RPI5_HOST
SERIAL_DEV=$RPI5_SERIAL_DEV
POWER_OFF_CMD=${RPI5_POWER_OFF_CMD:-}
POWER_ON_CMD=${RPI5_POWER_ON_CMD:-}
STATIC_IFACE=${RPI5_STATIC_IFACE:-}
STATIC_CIDR=${RPI5_STATIC_CIDR:-}

SETUP=bootc-raspberrypi5
MACHINE=raspberrypi5
SCRATCH="$REPO_ROOT/scratch"
mkdir -p "$SCRATCH"
RUN_ID=$(date -u +%Y%m%dT%H%M%SZ)
SERIAL_LOG="$SCRATCH/serial.log"
RUN_LOG="$SCRATCH/run-$RUN_ID.log"
DEPLOY_DIR="$REPO_ROOT/build/$SETUP/build/tmp/deploy/images/$MACHINE"

log() {
    echo "[$(date -u +%H:%M:%S)] $*" | tee -a "$RUN_LOG"
}

# Only true once we've actually staged+rebooted into a new deployment --
# an earlier failure (build/push) never touched the board, so there is
# nothing to roll back and fail() must not reboot it.
STAGED=0

fail() {
    log "FAIL: $*"
    cp "$SERIAL_LOG" "$SCRATCH/serial-$RUN_ID-FAILED.log" 2>/dev/null || true
    if [ "$STAGED" -eq 1 ]; then
        log "Attempting rollback over ssh to restore the board..."
        if ssh -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new -o BatchMode=yes \
            "root@$PI_HOST" 'bootc rollback && systemctl reboot' >>"$RUN_LOG" 2>&1; then
            log "Rollback issued."
        else
            log "ssh unreachable for rollback -- board needs manual recovery" \
                "(rollback over serial, or power-cycle)."
        fi
    else
        log "Board was never staged/rebooted this run -- leaving it untouched."
    fi
    exit 1
}

ensure_serial_capture() {
    if ! pgrep -f "cat $SERIAL_DEV" >/dev/null 2>&1; then
        log "Starting serial capture on $SERIAL_DEV -> $SERIAL_LOG"
        stty -F "$SERIAL_DEV" 115200 raw -echo -echoe -echok
        (cat "$SERIAL_DEV" >>"$SERIAL_LOG" 2>&1 &)
        sleep 1
    fi
}

serial_send() {
    printf '%s\r' "$1" >"$SERIAL_DEV"
}

# Wait for a fresh login prompt to appear in the serial log, looking
# only at bytes appended after $1 (a byte offset captured right when the
# reboot was issued) -- serial.log is append-only and never truncated,
# so scanning from the start (or even a fixed tail) risks matching a
# stale prompt from a previous boot instead of this one.
wait_for_serial_login() {
    since_offset=$1
    budget=$2
    waited=0
    while [ "$waited" -lt "$budget" ]; do
        if tail -c "+$((since_offset + 1))" "$SERIAL_LOG" 2>/dev/null \
            | grep -qE 'login:|Kernel panic|emergency mode'; then
            return 0
        fi
        sleep 3
        waited=$((waited + 3))
    done
    return 1
}

# (Re)assign the board's static IP over serial. Idempotent -- safe to
# resend. Only does anything if RPI5_STATIC_IFACE/_CIDR are set.
#
# Verified, not fire-and-forget: a settling getty can silently eat the
# typed command (a blind double-send was beaten in practice on
# 2026-07-19 -- both sends lost, run failed with the board healthy), so
# after each attempt the board is asked to print its addresses and the
# serial log is checked for the CIDR actually being configured. The
# probe greps for "inet $STATIC_CIDR" specifically because the echo of
# the 'ip addr add' command itself contains the bare CIDR -- matching
# that would confirm nothing beyond our own keystrokes arriving.
assign_static_ip_over_serial() {
    [ -n "$STATIC_IFACE" ] && [ -n "$STATIC_CIDR" ] || return 0
    log "Assigning $STATIC_CIDR to $STATIC_IFACE over serial"
    serial_send ""
    sleep 1
    serial_send "root"
    sleep 2
    attempt=1
    while [ "$attempt" -le 5 ]; do
        probe_offset=$(wc -c < "$SERIAL_LOG")
        serial_send "ip addr add $STATIC_CIDR dev $STATIC_IFACE"
        sleep 1
        serial_send "ip addr show $STATIC_IFACE"
        sleep 2
        if tail -c "+$((probe_offset + 1))" "$SERIAL_LOG" \
            | grep -q "inet $STATIC_CIDR"; then
            log "IP confirmed over serial (attempt $attempt)"
            return 0
        fi
        log "IP not confirmed over serial (attempt $attempt), retrying"
        attempt=$((attempt + 1))
    done
    # Fall through rather than fail hard: the ssh wait downstream gives
    # the definitive verdict, and its failure path explains recovery.
    log "WARNING: could not confirm $STATIC_CIDR on $STATIC_IFACE over serial"
    return 0
}

wait_for_ssh() {
    budget=$1
    waited=0
    while [ "$waited" -lt "$budget" ]; do
        if ssh -o ConnectTimeout=3 -o StrictHostKeyChecking=accept-new -o BatchMode=yes \
            "root@$PI_HOST" true 2>/dev/null; then
            return 0
        fi
        sleep 3
        waited=$((waited + 3))
    done
    return 1
}

pushed_digest() {
    skopeo inspect "oci:${DEPLOY_DIR}/bootc-image-base-latest-oci:latest" 2>>"$RUN_LOG" \
        | grep '"Digest"' | head -1 | sed 's/.*"\(sha256:[a-f0-9]*\)".*/\1/'
}

booted_digest() {
    ssh -o ConnectTimeout=5 -o BatchMode=yes "root@$PI_HOST" 'bootc status --format json' 2>>"$RUN_LOG" \
        | grep -o '"imageDigest":"[^"]*"' | head -1 | cut -d'"' -f4
}

log "=== Run $RUN_ID starting ==="
ensure_serial_capture

log "Build: bitbake bootc-image-base ($MACHINE)"
(
    # oe-init-build-env assumes a less strict shell (references unset
    # vars); relax nounset just for sourcing it, in this subshell only.
    set +u
    # shellcheck disable=SC1091
    . "$REPO_ROOT/build/$SETUP/build/init-build-env" >/dev/null
    set -u
    bitbake bootc-image-base
) >>"$RUN_LOG" 2>&1 || fail "build failed, see $RUN_LOG"

log "Push: scripts/bootc-push.sh $MACHINE"
REGISTRY="$REGISTRY" "$REPO_ROOT/scripts/bootc-push.sh" "$MACHINE" >>"$RUN_LOG" 2>&1 \
    || fail "push failed, see $RUN_LOG"

PUSHED_DIGEST=$(pushed_digest)
: "${PUSHED_DIGEST:?could not determine pushed digest, see $RUN_LOG}"
log "Pushed digest: $PUSHED_DIGEST"

log "Stage: bootc upgrade"
ssh -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new -o BatchMode=yes \
    "root@$PI_HOST" 'bootc upgrade' >>"$RUN_LOG" 2>&1 \
    || fail "bootc upgrade failed, see $RUN_LOG"
# Only now is there a staged deployment worth rolling back to on failure.
STAGED=1

REBOOT_OFFSET=$(wc -c <"$SERIAL_LOG" 2>/dev/null || echo 0)
log "Reboot"
# The reboot severs this ssh session, which can make it report non-zero
# even on complete success -- that is expected, not a failure signal.
ssh -o ConnectTimeout=5 -o BatchMode=yes "root@$PI_HOST" 'systemctl reboot' >>"$RUN_LOG" 2>&1 || true

log "Waiting for a fresh login prompt over serial (120s budget)"
wait_for_serial_login "$REBOOT_OFFSET" 120 \
    || fail "board did not reach a login prompt after reboot, see $SERIAL_LOG"
assign_static_ip_over_serial

log "Waiting for ssh (180s budget)"
if ! wait_for_ssh 180; then
    log "ssh did not come back within budget"
    if [ -n "$POWER_OFF_CMD" ] && [ -n "$POWER_ON_CMD" ]; then
        log "Power-cycling"
        POWERCYCLE_OFFSET=$(wc -c <"$SERIAL_LOG" 2>/dev/null || echo 0)
        eval "$POWER_OFF_CMD" >>"$RUN_LOG" 2>&1 || true
        sleep 5
        eval "$POWER_ON_CMD" >>"$RUN_LOG" 2>&1 || true
        wait_for_serial_login "$POWERCYCLE_OFFSET" 120 \
            || fail "board did not reach a login prompt after power-cycle, see $SERIAL_LOG"
        assign_static_ip_over_serial
        wait_for_ssh 180 || fail "board unreachable even after power-cycle"
    else
        fail "board unreachable and no power-cycle commands configured (RPI5_POWER_OFF_CMD/RPI5_POWER_ON_CMD)"
    fi
fi

log "Verifying booted digest"
BOOTED_DIGEST=$(booted_digest)
if [ "$BOOTED_DIGEST" != "$PUSHED_DIGEST" ]; then
    fail "booted digest ($BOOTED_DIGEST) != pushed digest ($PUSHED_DIGEST) -- board likely came back on the rollback deployment"
fi
log "Booted digest matches pushed digest: $BOOTED_DIGEST"

log "Running the hardware testimage gate"
(
    # oe-init-build-env assumes a less strict shell (references unset
    # vars); relax nounset just for sourcing it, in this subshell only.
    set +u
    # shellcheck disable=SC1091
    . "$REPO_ROOT/build/$SETUP/build/init-build-env" >/dev/null
    set -u
    bitbake bootc-image-base -c testimage
) >>"$RUN_LOG" 2>&1 || fail "testimage failed, see $RUN_LOG"

log "=== Run $RUN_ID PASSED ==="
