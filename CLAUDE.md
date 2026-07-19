# yocto-bootc — working notes for Claude

bootc (bootable containers) support for Yocto **wrynose**. `SPEC.md` is the
source of truth: consult it before structural changes, and record any design
deltas in its implementation-notes section.

## Build environment

bitbake-setup based (bootstrap clone in `./bitbake/`, **not** pip — the pypi
package is outdated). Setups live under `build/`:

```sh
source build/bootc-qemux86-64/build/init-build-env     # or bootc-raspberrypi5, bootc-raspberrypi4-64
bitbake bootc-image-base                # OCI + wic artifacts
bitbake bootc-image-base -c testimage   # boot in QEMU (OVMF+slirp) and run tests
```

Create a new machine setup with:

```sh
./bitbake/bin/bitbake-setup \
  --setting default top-dir-prefix $PWD --setting default top-dir-name build \
  init --non-interactive ./bootc-wrynose.conf.json bootc machine/<machine>
```

Long builds: run bitbake in the background and watch the log; disk is tight
(`rm_work` is enabled) — check `df -h /` before large builds and prefer
sharing `downloads/` and sstate between setups.

## Raspberry Pi hardware test loop (RPi5 / RPi4B, SPEC §9)

Host-specific lab settings come from `rpi-lab.conf` at the repo root
(git-ignored; create from the template in SPEC §9 if missing): a shared
`REGISTRY`, plus per-board `RPI5_HOST`/`RPI4_HOST`,
`RPI5_SERIAL_DEV`/`RPI4_SERIAL_DEV`, `RPI5_POWER_OFF_CMD`/`RPI4_POWER_OFF_CMD`,
`RPI5_POWER_ON_CMD`/`RPI4_POWER_ON_CMD`. Pick the prefix matching whichever
setup you sourced (`bootc-raspberrypi5` → `RPI5_*`, `bootc-raspberrypi4-64`
→ `RPI4_*`) and resolve it to the generic `$PI_HOST`/`$SERIAL_DEV`/
`$POWER_OFF_CMD`/`$POWER_ON_CMD` names used below.

### Iteration loop (OS-content changes — the normal case)

For RPi5, `scripts/rpi5-deploy-test.sh` runs the whole loop unattended
(SPEC §9 M11): build → push → stage → reboot → wait-for-login-over-serial
→ reassign the board's IP if `RPI5_STATIC_IFACE`/`RPI5_STATIC_CIDR` are
set → wait for ssh → verify booted digest == pushed digest → the M10
hardware testimage gate → verdict. On failure it saves a timestamped
serial-log copy and attempts `bootc rollback` over ssh, but only if it
actually got as far as staging an upgrade this run. Just run it and read
`scratch/run-<timestamp>.log`; the manual steps below are what it's
doing internally, useful for debugging a failed run or for RPi4B (no
script yet):

1. Build: `bitbake bootc-image-base` in the matching setup (raspberrypi5
   or raspberrypi4-64; background task, wait for completion).
2. Push: `scripts/bootc-push.sh` (skopeo → `$REGISTRY`, tls-verify off).
3. Start serial capture BEFORE touching the board and keep it running:
   `socat $SERIAL_DEV,b115200,raw - >> scratch/serial.log` as a background
   task, with a Monitor on the log filtering
   `login:|Kernel panic|ostree|bootc|FAILED|emergency`.
4. Stage: `ssh root@$PI_HOST 'bootc upgrade'`, checked on its own — only
   once this succeeds is there anything worth rolling back to on a later
   failure. Then reboot as a **separate** ssh call,
   `ssh root@$PI_HOST 'systemctl reboot'`, and ignore its exit code (the
   reboot severing the connection can itself look like a failure).
5. Wait for a fresh login prompt in the serial log (~120s budget) before
   sending anything over serial — a fixed short sleep is not enough
   (U-Boot + kernel + systemd boot took ~40s in testing) and sending
   into a not-yet-ready getty silently loses the input. Scan only bytes
   *after* the offset captured when the reboot was issued — serial.log is
   append-only and never truncated, so a plain tail/grep for `login:` can
   match a stale prompt left over from a previous boot.
6. Wait for ssh (poll in a background until-loop, ~180s budget). If it never
   returns: power-cycle via `$POWER_OFF_CMD` / `$POWER_ON_CMD` (same
   login-prompt wait applies after power-on too), then check which
   deployment the board is on (`bootc status`) before concluding
   anything — coming back on the old deployment means the new image failed,
   not the loop.
7. Verify: `ssh root@$PI_HOST bootc status --format json` — the booted
   image digest must equal the digest that was pushed. Then run the full
   gate: `bitbake bootc-image-base -c testimage` with the hardware-testing
   fragment (simpleremote).
8. On failure: save `scratch/serial.log` and the testimage log next to your
   analysis; restore the board with `ssh root@$PI_HOST bootc rollback &&
   systemctl reboot` (over serial if ssh is dead) before iterating —
   but only if a new deployment was actually staged; a failure before
   that point (e.g. the build itself) never touched the board, so
   there's nothing to roll back and no reason to reboot it.

### Direct-Ethernet-cable rig (no DHCP on the link)

If the board is reached over a point-to-point Ethernet cable rather than
the lab LAN: the board's IP is set at runtime over serial
(`ip addr add $RPI_HOST/24 dev eth0`) and does **not** persist across a
reboot or reflash (it's not written to a network config file) — reset it
after every reboot before assuming ssh is reachable. On the build-host
side, a NetworkManager connection for the link can also drop when the
board power-cycles; if ping/ssh to the board suddenly fail with the host
interface itself looking fine, check `nmcli device status` and
`nmcli connection up <name>` before assuming the board is the problem.
Serial quirk: the first command sent immediately after a login prompt
can lose its leading characters (login/getty still settling) — if a
command's echo looks truncated or produces a bogus "not found" error,
just resend it. Don't send anything until you've actually seen a fresh
`login:` in the serial log, scanning only bytes appended after the
reboot — a fixed sleep guessed too short in practice, and the log is
append-only so an old prompt can still be sitting in whatever you tail.

### Rules for the loop

- Never leave the board powered off or mid-flash at the end of a turn.
- Full disk reflashes are **manual** (no SD mux): if a change touches the
  partition layout, U-Boot, firmware files, or the ESP, stop and ask the
  user to reflash instead of looping — `bootc upgrade` only updates OS
  content.
- Don't run two loop iterations concurrently; the registry tag `latest` is
  the coordination point.
- Serial log is the ground truth for boot failures; ssh silence alone is
  ambiguous.

## Gotchas already learned (details in SPEC §8)

- pseudo is allowlist-based (`PSEUDO_INCLUDE_PATHS`); copy trees with tar
  pipes under pseudo, not `cp -a`.
- wks files live in `files/wic/`; sfdisk wants full GPT type GUIDs.
- ostree's grub2 backend writes `boot/loader.N/grub.cfg`; the ESP stub
  chains to `/boot/loader/grub.cfg`.
- The deployed commit must carry `ostree.manifest*` +
  `ostree.container.image-config` metadata and a
  `ostree/container/blob/<digest>` layer ref or `bootc status` fails.
- Target ostree needs `libarchive` in `PACKAGECONFIG` (not in meta-oe's
  default) or `bootc upgrade`/`switch` fails on the first real registry
  pull with "not compiled with libarchive support" — build-time testing
  never catches this since it doesn't exercise a registry pull on-target.
  If the currently-deployed system predates the fix, it can't pull its
  own cure (the broken binary is what does the import); bootstrap once
  via a manual reflash, then network upgrades work from then on.
- Target podman must use the `overlay` graph driver
  (`container-host-config.bbappend`); meta-virtualization's stock
  `storage.conf` says `vfs`, which copies the whole merged tree per
  layer and fills the disk on any real multi-layer pull. The single-layer
  OEQA podman smoke test cannot catch a regression here.
- The wic root partition is rootfs + `IMAGE_ROOTFS_EXTRA_SPACE` at
  flash time; the `bootc-growfs` service grows it to fill the disk on
  boot. It deliberately avoids systemd-repart (libfdisk GPT writes
  clobber the hybrid MBR the RPi boot ROM needs) — keep the sector-0
  backup/restore in the script if it's ever reworked.
- `bitbake <image> -c testimage` scans every layer's
  `lib/oeqa/runtime/cases/` unconditionally (`get_runtime_paths()` in
  testimage.bbclass) — a broken module anywhere blows up the whole run
  before any of our tests execute, regardless of `TEST_SUITES`. RPi
  setups currently need a local (untracked, `build/` is gitignored) fix
  to meta-raspberrypi's `wrynose`-branch `parselogs_rpi.py`, which
  references a `common_errors` name that no longer exists in this
  oe-core's `parselogs.py`; see SPEC §9's M10 note. Re-check after any
  fresh `bitbake-setup init`.
- Commits: author Rob Woolley <rob.woolley@windriver.com>, with
  `Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>` and
  `Signed-off-by: Rob Woolley <rob.woolley@windriver.com>`.
