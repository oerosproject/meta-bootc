# SPEC: bootc support for the Yocto Project (meta-bootc)

**Status:** Phase 1 implemented; all milestones (M0–M6) met on qemux86-64 (see §8 implementation notes). Phase 2 (Raspberry Pi 5, §9) **complete**: M7–M12 all met and hardware-verified (2026-07-18) — build environment, boot chain, registry/upgrade/rollback path, the OEQA suite over `simpleremote`, a fully unattended build→push→upgrade→reboot→verify→test loop (`scripts/rpi5-deploy-test.sh`), and a real trivial change (os-release `VARIANT=bootc`) demonstrated end to end through it with no manual intervention. Phase 3 (§10, systemd-sysext support) **complete** and hardware-verified (2026-07-19). Raspberry Pi 4B added as a second supported machine (build-verified only, pending hardware). Remaining future work: composefs, BIOS boot, bootupd, extending the hardware loop to Raspberry Pi 4B, a runtime-independent sysext update path (deferred by design, see §10).
**Date:** 2026-07-17
**Author:** Claude (with Rob Woolley)

## 1. Overview

Add [bootc](https://github.com/bootc-dev/bootc) (bootable containers) support to the
Yocto Project as a new standalone layer, **meta-bootc**, targeting the **wrynose**
(6.0) release series and using the latest container stack from
**meta-virtualization** (wrynose branch).

bootc's model: an OCI container image containing a full OS (kernel under
`/usr/lib/modules/<ver>/vmlinuz`, systemd, ostree) is the source of truth. A disk
image is the physical instantiation; at runtime, `bootc upgrade`/`bootc switch`
pull a new container image and stage it as a new ostree deployment, giving
transactional, image-based OS updates.

### Goals

1. A `bootc` recipe (v1.16.4, latest stable) that cross-compiles for any MACHINE.
2. Image classes that produce, from a normal Yocto rootfs:
   - **(a)** a bootc-compatible **OCI container image** (the upgrade source of truth), and
   - **(b)** a bootable **UEFI disk image** (wic) with an ostree deployment whose
     origin points at (a), so `bootc status`/`upgrade`/`switch` work on the target.
3. MACHINE-agnostic design, validated on **qemux86-64** booting under **OVMF (UEFI)**.
4. Automated testing: OEQA runtime tests via `testimage` **plus** a convenience
   script for quick local QEMU runs.
5. Reproducible environment via **bitbake-setup** with a JSON configuration
   extending the official `oe-nodistro-wrynose` registry entry.

### Non-goals (this iteration)

- Legacy BIOS boot (UEFI only; BIOS documented as future work).
- bootupd integration (no bootupd recipe exists in any layer; bootloader updates
  are out of scope — GRUB is installed once at disk-image creation time).
- composefs-backed storage (bootc supports it; we start with plain ostree,
  composefs is future work).
- SecureBoot, disk encryption, aboot/other bootloaders.
- Building the disk image *from* the OCI image with `bootc install`/
  `bootc-image-builder` (requires running the target container under a privileged
  podman at build time — not possible in a cross-build; see §6.3).

## 2. Pinned versions

| Component | Version / branch | Source |
|---|---|---|
| bitbake | 2.18 | git.openembedded.org/bitbake |
| openembedded-core | wrynose | git.openembedded.org/openembedded-core |
| meta-openembedded | wrynose (meta-oe, meta-python, meta-networking, meta-filesystems) | git.openembedded.org/meta-openembedded |
| meta-virtualization | wrynose | git.yoctoproject.org/meta-virtualization |
| bootc | v1.16.4 | github.com/bootc-dev/bootc (crate:// vendored deps) |
| ostree | 2026.1 (from meta-oe) | existing recipe |
| Init | systemd (required by bootc) | oe-core |
| Firmware | OVMF (`ovmf` from oe-core) | existing recipe |

## 3. Repository / environment layout

```
yocto-bootc/                      # this project
├── SPEC.md                       # this document
├── meta-bootc/                   # the deliverable layer
└── bootc-wrynose.conf.json       # bitbake-setup configuration
```

`bootc-wrynose.conf.json` extends the upstream `oe-nodistro-wrynose` config with
meta-openembedded, meta-virtualization, and meta-bootc (as a local layer), plus a
`bootc` configuration entry that selects the needed layers, `machine/qemux86-64`
fragment, systemd, and testimage settings. Setup is one command:

```
bitbake-setup init ./bootc-wrynose.conf.json
```

bitbake-setup places builds under `~/builds` by default; we will configure its
top-level directory inside this project (or honor the user's existing
bitbake-setup settings) — decided at implementation time based on disk layout.

## 4. Layer design: meta-bootc

```
meta-bootc/
├── conf/layer.conf                       # LAYERSERIES_COMPAT = "wrynose"; depends: core, meta-oe, virtualization-layer
├── classes-recipe/
│   ├── bootc-oci-image.bbclass           # rootfs → bootc-compatible OCI archive
│   └── bootc-disk-image.bbclass          # rootfs → ostree repo → wic UEFI disk
├── recipes-bootc/bootc/
│   ├── bootc_1.16.4.bb                   # cargo-based recipe
│   ├── bootc-crates.inc                  # generated crate:// list
│   └── files/                            # systemd units tweaks, patches if needed
├── recipes-bootc/images/
│   └── bootc-image-base.bb               # reference image (systemd + bootc + podman)
├── recipes-bsp/ovmf/                     # only if oe-core needs appends (expected: none)
├── wic/bootc-efi.wks.in                  # ESP + root(ostree) layout
├── lib/oeqa/runtime/cases/bootc.py       # OEQA runtime tests
├── scripts/run-bootc-qemu.sh             # convenience QEMU launcher
├── conf/templates/… or fragments/        # OE config fragment(s): systemd, testimage, bootc image opts
└── README.md                             # setup, build, test, porting-to-new-MACHINE guide
```

### 4.1 `bootc` recipe

- `inherit cargo cargo-update-recipe-crates`; SRC_URI from the v1.16.4 tag +
  generated `bootc-crates.inc` (`bitbake -c update_crates bootc` maintains it).
- Runtime deps: `ostree`, `skopeo` (image pulls use containers-image via skopeo
  where needed), `util-linux`, `systemd`.
- Build deps: `ostree` (libostree via pkg-config), `openssl`, `glib-2.0`.
- Installs: `/usr/bin/bootc`, systemd units (`bootc-fetch-apply-updates.timer`
  etc.), man pages off by default.
- `BBCLASSEXTEND = "native"` is **not** attempted (bootc is target-only;
  build-time work uses ostree-native + standard OCI tooling instead).

### 4.2 `bootc-oci-image.bbclass` (artifact a)

Runs after `do_rootfs` on an image recipe:

1. Verify bootc conventions in the rootfs: kernel + initramfs staged as
   `/usr/lib/modules/${KERNEL_VERSION}/vmlinuz` and `initramfs.img` (class
   relocates them from `/boot`), `/usr` layout, machine-id absent,
   `/var` content moved to systemd-tmpfiles factory defaults where practical.
2. `ostree commit` the prepared rootfs into a build-side bare-user repo
   (**ostree-native**; see risk R2).
3. Encapsulate the commit as an OCI archive. Primary: `ostree container
   encapsulate` if available in ostree 2026.1-native; fallback: assemble the OCI
   image directly from the committed tree using `sloci-image`/`umoci`
   (meta-virtualization) with the required config: label `containers.bootc=1`,
   `ostree.bootable=true`, kernel in `/usr/lib/modules`.
4. Deploy artifacts: `${IMGDEPLOYDIR}/${IMAGE_NAME}.bootc-oci.tar` (+ symlink),
   with the canonical image reference recorded (e.g.
   `ostree-unverified-image:oci-archive:...` / configurable
   `BOOTC_IMAGE_REFERENCE` for a registry URL).

Variables: `BOOTC_IMAGE_REFERENCE`, `BOOTC_OCI_TAG`, `BOOTC_OSNAME` (default
`yocto`).

### 4.3 `bootc-disk-image.bbclass` + `bootc-efi.wks.in` (artifact b)

Build-time equivalent of `bootc install to-filesystem`, done with host tools
(no target code execution):

1. From the same ostree commit, `ostree admin init-fs` + `os-init` + `deploy`
   into a staging root (ostree-native), producing `/ostree/deploy/<osname>/...`
   with the three-way `/etc` merge and bootloader entries
   (`/boot/loader/entries`).
2. Write the deployment **origin file** with
   `container-image-reference=<BOOTC_IMAGE_REFERENCE>` so bootc recognizes and
   can upgrade the deployment (risk R1).
3. wic assembles: ESP (grub-efi standalone + `grub.cfg` using ostree's grub2
   integration, `bootfs`), root partition carrying the ostree sysroot.
   `root=` karg via `ostree=` boot argument as standard for ostree systems.
4. Output: `${IMAGE_NAME}.wic{,.qcow2}` bootable directly by
   `runqemu ... ovmf` or the convenience script.

MACHINE-agnostic: the classes only assume UEFI + wic; kernel/dtb specifics stay
in normal Yocto machine config. qemux86-64 is the reference and CI target.

### 4.4 Reference image

`bootc-image-base.bb`: `core-image` based; systemd, `bootc`, `ostree`, `podman`
(from meta-virtualization, exercising the latest container work: netavark,
aardvark-dns, crun), ssh server for testimage. Inherits both classes.

## 5. Testing

### 5.1 OEQA (`bitbake bootc-image-base -c testimage`)

Runtime cases in `lib/oeqa/runtime/cases/bootc.py`, run against the wic image
booted under OVMF via the standard testimage/runqemu machinery:

| Test | Assertion |
|---|---|
| `test_boot_systemd` | system reaches `running`/`degraded==false` state |
| `test_bootc_status` | `bootc status --json` shows the booted deployment with our image reference |
| `test_ostree_state` | `ostree admin status` shows one deployment, correct osname |
| `test_podman_smoke` | `podman run --rm <local oci-archive> true` succeeds (no network pulls) |
| `test_bootc_upgrade` (stretch) | serve the OCI archive to the guest (virtfs/9p share or TCP registry), `bootc switch` + reboot lands on new deployment |

The upgrade test is a **stretch goal** in this iteration: pass/fail of the first
four is the acceptance gate; the upgrade test may land as `@skipUnless` on an
env knob if guest↔host image transport proves fragile.

Still unimplemented as of M9 (2026-07-18): the underlying upgrade/rollback
mechanism it would exercise is now proven working (verified by hand against
real RPi5 hardware and a real registry, see §9's M9 implementation note —
including a real target-side bug, missing `libarchive` support in ostree,
that this kind of test would have caught earlier), but `test_bootc_upgrade`
itself, as an automated qemu-based OEQA case, hasn't been written.

### 5.2 Convenience script

`scripts/run-bootc-qemu.sh`: wraps `runqemu bootc-image-base wic ovmf
nographic` with sane defaults; `--ssh` port-forward flag for interactive
poking.

## 6. Risks & mitigations

- **R1 — bootc may not accept a hand-deployed ostree sysroot.** bootc expects
  deployments it (or rpm-ostree) created. Mitigation: craft the origin file and
  sysroot exactly as `bootc install` does (verified against bootc 1.16 source);
  fallback is patching bootc's compatibility check (carried in the recipe as a
  clearly-marked patch) — acceptable for a first iteration, flagged upstream.
- **R2 — ostree-native availability.** meta-oe's ostree recipe may not
  BBCLASSEXTEND to native, or native may lack the container/encapsulate CLI.
  Mitigation: `.bbappend` (or bundled recipe) enabling native + required
  configure flags; OCI fallback path via umoci/sloci-image needs no ostree
  container support.
- **R3 — Disk space (82 GB free).** Full build with rust + container stack +
  systemd estimated 50–70 GB. Mitigation: `INHERIT += "rm_work"` in the build
  config fragment, single MACHINE, monitor with `df` between phases.
- **R4 — bootc crate vendoring.** ~400 crates; `cargo-update-recipe-crates`
  automates it, but any crate needing host libs (e.g. `openssl-sys`,
  `ostree-sys`) needs DEPENDS wiring. Known-quantity work, just fiddly.
- **R5 — First-boot writable state.** bootc/ostree expect `/var` and `/etc`
  semantics (systemd-tmpfiles population, `/etc` three-way merge). Yocto images
  put real content in `/var`. Mitigation: class moves `/var` content into
  tmpfiles.d factory handling; documented limitation for packages that don't
  cope.

## 7. Milestones & acceptance criteria

| # | Milestone | Acceptance |
|---|---|---|
| M0 | Environment | `bitbake-setup init` from our JSON checks out all wrynose layers; `bitbake -p` parses with meta-bootc added |
| M1 | bootc recipe | `bitbake bootc` succeeds for qemux86-64; binary present in a testable image; `bootc --version` == 1.16.4 |
| M2 | OCI artifact | `bootc-image-base.bootc-oci.tar` produced; `skopeo inspect` shows bootc labels; kernel present under `/usr/lib/modules` |
| M3 | Disk artifact | wic image boots under OVMF in QEMU to a systemd login; rootfs is an ostree deployment |
| M4 | bootc functional | `bootc status` on the booted system reports the container image reference (R1 retired) |
| M5 | Automated tests | `-c testimage` green on the four core tests; convenience script works |
| M6 | Docs | README covers setup, build, test, adding a new MACHINE |

Each milestone lands as a coherent commit(s) in this project (git init as part
of M0). Implementation proceeds strictly in milestone order; spec updated if
reality diverges (spec-driven: the spec stays the source of truth).

## 8. Implementation notes (deltas from the original design)

Decisions made while implementing, kept here so the spec stays authoritative:

- **Fragments are namespaced by layer collection**: the fragments are
  `bootc/base`, `bootc/testing`, `bootc/rm-work` (collection name `bootc`,
  flat files under `conf/fragments/`), and require
  `BB_CONF_FRAGMENT_SUMMARY`/`_DESCRIPTION` variables.
- **wic is an external project in wrynose** (`wic_0.3.0`): custom bootloader
  configfiles are no longer searchable from layers, so the ESP is assembled
  as a plain directory (`BOOTC_ESP_DIR`: grub-efi binary + stub grub.cfg) and
  turned into the vfat partition with the generic `rootfs` source plugin —
  no `bootimg-efi` involvement. wks files live in `files/wic/` (the wrynose
  `WKS_SEARCH_PATH`).
- **Boot chain**: ESP stub grub.cfg (`set root=(hd0,gpt2)`) chains to
  `/boot/grub2/grub.cfg` on the root partition, which ostree(-native)
  generates from the BLS entries via its bundled `ostree-grub-generator`
  (`OSTREE_BOOT_PARTITION=/boot` at build time). A meta-bootc bbappend adds
  `builtin-grub2-mkconfig` to target ostree so on-device upgrades regenerate
  the same file; the ESP stub never changes.
- **ostree-native availability** (risk R2): retired — meta-oe's ostree already
  BBCLASSEXTENDs to native and its native config bundles the grub generator.
- **bootc git-sourced crates** (composefs-rs, bcvk are cargo *workspaces*):
  oe-core's `cargo_common_do_patch_paths` only patches repo-root crates, so
  the recipe disables it and writes per-crate `[patch]` entries pointing into
  each workspace's `crates/` subdirectories.
- **Initramfs**: `bootc-initramfs` (initramfs-framework: udev + rootfs +
  a new `initramfs-module-ostree` running `ostree-prepare-root` from
  meta-oe's `ostree-switchroot` package) is bundled into the image at
  `/usr/lib/modules/<kver>/initramfs.img`, per bootc convention.
- **/var handling**: rootfs `/var` content moves to `/usr/share/factory/var`
  with generated `tmpfiles.d` `C` entries (bootc model: /var is machine-local
  state seeded on first boot). Symlinks and `/var/volatile` stay in the image
  (runtime plumbing other rootfs machinery relies on). The move happens in
  `IMAGE_PREPROCESS_COMMAND`, not `ROOTFS_POSTPROCESS_COMMAND`, because the
  package manager needs its /var state during the rest of do_rootfs.
- **Boot chain, refined**: ostree's grub2 backend writes the generated config
  to `boot/loader.<N>/grub.cfg` (swapped via the `boot/loader` symlink);
  `boot/grub2/grub.cfg` is a static installer-created redirect. The ESP stub
  therefore chains to `/boot/loader/grub.cfg`. Kernel args use
  `--karg-append` (plain `--karg` collapses repeated keys like `console=`),
  and the serial console is listed last so userspace output lands on it.
- **Initramfs pivot**: meta-oe packages only the *static* PID1-only
  `ostree-prepare-root`, and the full variant would drag glib into the
  initramfs. `initramfs-module-ostree` therefore implements the classic
  prepare-root sequence in shell (bind deployment, expose physical sysroot
  at /sysroot, pre-mount /run with the `ostree-booted` marker, move onto
  `$ROOTFS_DIR`). /var comes from the stateroot at runtime via ostree's own
  systemd generator.
- **pseudo in wrynose is allowlist-based**: custom image tasks staging trees
  outside the standard rootfs/image dirs must extend
  `PSEUDO_INCLUDE_PATHS`, and file copies under pseudo should use tar pipes
  rather than `cp -a`.
- **wic 0.3.0 uses sfdisk**: GPT partition types must be full GUIDs
  (`EF00`-style sgdisk shorthand fails).
- **podman graph driver forced to overlay on target (2026-07-19)**:
  meta-virtualization's `container-host-config` ships `storage.conf`
  with `driver = "vfs"` — chosen for build-time container deployment
  under pseudo, but pathological at runtime: vfs has no layering, so
  each pulled layer is a full copy of the merged tree below it. Found
  pulling a real 11-layer ~1 GB application image on RPi5 hardware:
  the pull wrote > 5.6 GB before filling the disk; under overlay the
  same pull is ~1 GB and took 2m38s. Same detection gap as the M9
  libarchive bug — the OEQA podman smoke test uses a single-layer
  local image too small to hurt under vfs. Fixed by
  `container-host-config.bbappend` sed'ing the driver to `overlay`,
  scoped `:class-target` so native/nativesdk keep vfs for the
  build-time case the default was written for (overlayfs support in
  the target kernel is already guaranteed — systemd-sysext requires it).
- **Root partition size was a known limitation, now fixed by
  `bootc-growfs` (2026-07-19)**: the wic image is sized to rootfs +
  `IMAGE_ROOTFS_EXTRA_SPACE` and nothing grew it on boot, so a board
  had the same ~1 GB root whether the SD card was 8 GB or 512 GB. The
  lab RPi5's partition was first grown in place by hand (sfdisk
  dump-rewrite with the hybrid-MBR entries restored afterward — then
  online resize2fs), and that exact procedure is now packaged as
  `bootc-growfs`: a oneshot systemd service + BusyBox-compatible shell
  script in the base image that, on every boot, grows the sysroot's
  backing partition and ext4 filesystem to fill the disk (idempotent
  no-op under a 64 MiB gain threshold, only if it's the last
  partition, GPT only). **Deliberately not systemd-repart**: libfdisk-
  based GPT writers regenerate sector 0 as a plain protective MBR,
  which on the gpt-hybrid RPi layout destroys the hybrid MBR the boot
  ROM reads the firmware FAT through — bricking the board at the next
  power cycle. The script backs up sector 0 and restores the four MBR
  partition slots after the GPT write (a harmless protective-MBR
  rewrite on plain-GPT machines like qemux86-64). Growth verified in
  QEMU by enlarging the deployed wic before boot; the no-op path
  verified on the (already-grown) RPi5 board; a real RPi first-boot
  growth exercises at the next manual reflash.

## 9. Phase 2: Raspberry Pi 5 (complete)

Decisions (2026-07-17): boot via **U-Boot in EFI mode loading grub-efi**
(reuses the whole existing grub → `/boot/loader/grub.cfg` → ostree chain);
HIL rig is **Ethernet+ssh, USB serial console, remote power control** (no SD
mux — full reflashes stay manual); tests run through **oeqa
`simpleremote`**; updates flow through a **local OCI registry on the build
host**.

### Milestones

| # | Milestone | Acceptance |
|---|---|---|
| M7 | RPi5 build environment | meta-raspberrypi (wrynose) added to `bootc-wrynose.conf.json` and the machine fragment choices; `bitbake-setup init ... bootc machine/raspberrypi5` produces a parsing setup; `bitbake bootc` succeeds for cortexa76 |
| M8 | U-Boot EFI boot chain + RPi5 disk layout | `RPI_USE_U_BOOT=1`; wic layout with partition 1 = RPi firmware FAT (firmware + config.txt + u-boot + `EFI/BOOT/bootaa64.efi` + grub stub, doubling as ESP) and partition 2 = ostree sysroot; DTBs staged per ostree convention (`/usr/lib/modules/<kver>/dtb/`) and referenced from BLS entries; `BOOTC_KERNEL_ARGS` machine override for `console=ttyAMA10`. Image boots to login on the physical board (manual flash, verified over serial) |
| M9 | Registry + upgrade path | Local registry container on the build host; `scripts/bootc-push.sh` pushes the OCI artifact; a dev fragment configures the target's `registries.conf` for the insecure LAN registry; on the Pi `bootc upgrade` stages the new image and reboot lands on it; `bootc rollback` returns to the previous deployment |
| M10 | Hardware testimage | `bootc/hardware-testing` fragment: `TEST_TARGET = "simpleremote"`, `TEST_TARGET_IP`/`TEST_SERVER_IP`; the existing bootc OEQA suite passes against the physical Pi |
| M11 | Automated HIL loop | `scripts/rpi5-deploy-test.sh` runs build → push → upgrade → reboot → wait-for-ssh → testimage → verdict unattended, with serial capture and a configurable power-cycle hook for hang recovery; loop instructions for Claude land in `CLAUDE.md` |
| M12 | Docs & close-out | README/SPEC updated; a trivial change (e.g. os-release edit) demonstrated end-to-end through the loop without human intervention |

### Phase-2 risks

- **R6 — grub-efi under U-Boot EFI on bcm2712.** ~~The RPi5 U-Boot EFI
  implementation is younger than x86 UEFI.~~ **Resolved (2026-07-18):**
  boots cleanly on hardware; no fallback needed.
- **R7 — grub disk naming.** ~~`(hd0,gpt2)` naming under U-Boot EFI may
  differ.~~ **Not triggered (2026-07-18):** `(hd0,gpt2)` was correct as-is
  on the RPi5 board tested; the `search --label` fallback added as
  defense-in-depth remains unexercised.
- **R8 — RPi firmware partition-table expectations.** The RPi boot ROM
  reads the FAT firmware partition from MBR; wic's `gpt-hybrid` ptable
  covers this if plain GPT fails.
- **R9 — Disk budget.** A second MACHINE (aarch64) roughly doubles tmp/;
  keep `rm_work`, shared sstate/downloads, and delete the qemux86-64 tmp
  dir if the disk runs short.
- **R10 — DTB flow.** ~~U-Boot's EFI implementation normally hands its
  own DTB to the OS via EFI configuration table, which may make BLS
  `devicetree` entries unnecessary (or conflicting).~~ **Resolved
  (2026-07-18):** the `fdtdir` BLS entry boots fine on hardware; no
  conflict observed with whatever U-Boot does with the DTB internally.

### Automated test loop (design)

One lab-config file (`rpi-lab.conf`, git-ignored, host-specific) feeds every
script. It covers both boards that can sit in the rig — RPi5 and RPi4B —
with a shared registry and per-board settings under an `RPI5_`/`RPI4_`
prefix; scripts select the prefix matching the `MACHINE` they were built
for:

```sh
REGISTRY=<build-host-ip>:5000       # plain-HTTP dev registry, shared

RPI5_HOST=<ip-or-name>              # ssh target (root)
RPI5_SERIAL_DEV=/dev/ttyUSB0        # RPi5 debug UART
RPI5_POWER_OFF_CMD='...'            # e.g. curl to smart plug / PDU outlet off
RPI5_POWER_ON_CMD='...'

RPI4_HOST=<ip-or-name>
RPI4_SERIAL_DEV=/dev/ttyUSB1
RPI4_POWER_OFF_CMD='...'
RPI4_POWER_ON_CMD='...'
```

Loop stages (all driven from the build host; `$PI_HOST`/`$SERIAL_DEV`/
`$POWER_OFF_CMD`/`$POWER_ON_CMD` below stand for whichever board's
prefixed variables are in play):

1. **Build** — `bitbake bootc-image-base` (raspberrypi5 or
   raspberrypi4-64 setup).
2. **Push** — `bootc-push.sh`: `skopeo copy oci:<deploy>/bootc-image-base-latest-oci:latest docker://$REGISTRY/bootc-image-base:latest --dest-tls-verify=false`.
3. **Stage** — `ssh root@$PI_HOST bootc upgrade` (image reference already
   points at the registry, so this pulls and stages the new deployment).
4. **Reboot** — `ssh root@$PI_HOST systemctl reboot`; serial log captured
   continuously (`socat $SERIAL_DEV,b115200,raw - >> serial.log`).
5. **Wait** — poll ssh until reachable; on timeout, `$POWER_OFF_CMD`/`$POWER_ON_CMD`
   power-cycle; if the board comes back on the old deployment, treat as
   regression (bootc kept the rollback deployment).
6. **Test** — `bitbake bootc-image-base -c testimage` with the
   hardware-testing fragment (simpleremote), or the quick in-script checks
   (`bootc status --format json` booted digest == pushed digest).
7. **Verdict** — pass: iterate; fail: collect `serial.log` + testimage logs,
   `bootc rollback` over ssh (or serial if ssh is down) to restore the board.

Claude-facing operational instructions for running this loop live in
`CLAUDE.md` at the repository root.

### Phase-2 implementation notes

- **M7 (2026-07-18)**: meta-raspberrypi (wrynose) added to the config's
  global `bb-layers` — it applies to every setup, not just raspberrypi5,
  since bitbake-setup has no per-machine layer lists; it parses cleanly
  alongside the qemu machines. `machine/raspberrypi5` resolves through
  oe-core's built-in machine fragment mechanism (no meta-bootc fragment
  needed). `bitbake bootc` for cortexa76 completed with zero warnings;
  kernel is linux-raspberrypi 6.18.
- **M8 (2026-07-18), build side**: `bootc_populate_esp()` factored out of
  `bootc-disk-image.bbclass` with an `:rpi` append that layers the RPi
  firmware bootfiles, board DTBs/overlays (firmware layout, so the GPU
  fixes up the right one), and `u-boot.bin` as `kernel_2712.img` onto the
  ESP; deliberately no `boot.scr`, so U-Boot's standard boot order falls
  through to the EFI path and loads `EFI/BOOT/bootaa64.efi`. New
  `bootc-efi-rpi.wks.in`: 128M `--mbr` firmware/ESP + otaroot on
  `gpt-hybrid` (R8) — confirmed by `sfdisk -d` (GPT, `hd0,gpt2` intact)
  and `fdisk -t dos` (hybrid MBR the boot ROM reads) on the built .wic.
  R7 addressed defensively: the grub stub keeps the static
  `set root=(hd0,gpt2)` and adds `search --no-floppy --set=root --label
  otaroot` (needs `search_label` in `GRUB_BUILDIN`, added via a
  `grub-efi_%.bbappend`) so disk-naming differences under U-Boot EFI
  self-correct; not yet exercised against real U-Boot EFI naming.
  DTBs move from kernel-devicetree's flat `/boot` install to
  `/usr/lib/modules/<kver>/dtb/` in `bootc-image.bbclass`; confirmed
  ostree (2026.1 source) deploys that directory verbatim and emits an
  `fdtdir` BLS keyword (R10) rather than a single `devicetree` entry —
  seen in the built image's `ostree-1.conf` and generated `grub.cfg`.
  `BOOTC_KERNEL_ARGS:raspberrypi5` sets `console=ttyAMA10,115200`,
  confirmed in both. `RPI_USE_U_BOOT:rpi = "1"` set globally in
  `bootc/base`. Build succeeded with zero warnings; static image
  inspection (sfdisk/fdisk/mdir/debugfs) confirms partition table, ESP
  contents, BLS entry, and deployed dtb/ directory all match the design.
  qemux86-64 regression (rebuild + full OEQA testimage) stayed green
  after the shared grub-stub change.
  **Hardware-verified (2026-07-18)**: manually flashed to SD and booted
  on a physical RPi5. `bootc status` confirms the deployment: `Booted
  image: localhost:5000/bootc-image-base:latest`, correct `arm64` arch,
  valid digest. The kernel's `EXT4-fs (mmcblk0p2): re-mounted ...` line
  in the boot log confirms the otaroot partition (gpt2/mmcblk0p2)
  mounted as designed. This exercises the full chain end to end for the
  first time on real hardware — U-Boot EFI → grub-efi → BLS → ostree
  deploy — closing R6 (grub-efi under U-Boot EFI works) and R10 (fdtdir
  handoff doesn't conflict with anything U-Boot does with the DTB). R7
  (disk naming) wasn't distinguishing here since `(hd0,gpt2)` is correct
  on this board; the `search --label` fallback remains unexercised.
  **M8 closed.**
  Follow-up for M9: the booted `container-image-reference` is
  `localhost:5000/...`, baked in from `bootc/base`'s
  `BOOTC_IMAGE_REFERENCE` default — on the *board* `localhost` resolves
  to itself, not the build host, so `bootc upgrade` won't reach the LAN
  registry as-is. Fixable with `bootc switch <build-host>:5000/...`
  after M9 stands up the registry (an origin update, not a reflash), or
  by setting `BOOTC_IMAGE_REFERENCE` to the real registry address before
  the next flash.
- **M9 (2026-07-18), hardware-verified**: new `bootc/dev-registry`
  fragment (`BOOTC_DEV_REGISTRY`, default overridden per-lab in
  `local.conf`) rewrites `BOOTC_IMAGE_REFERENCE` to point at the LAN
  registry and bakes a `registries.conf.d` snippet marking it insecure
  (HTTP); the write happens via `IMAGE_PREPROCESS_COMMAND`, scoped
  `:pn-bootc-image-base` since `IMAGE_PREPROCESS_COMMAND` is global and
  `bootc-initramfs` doesn't inherit `bootc-image.bbclass` (a first
  attempt without the `pn-` scope warned with "Function ... doesn't
  exist" on that recipe). `scripts/bootc-push.sh` added
  (`skopeo copy oci:<deploy>/<image>-latest-oci:latest
  docker://$REGISTRY/<image>:latest --dest-tls-verify=false`, reads
  `REGISTRY` from `rpi-lab.conf`).
  Rig for this session: direct Ethernet cable, build host and RPi5
  statically addressed point-to-point (no DHCP on the link;
  the board's IP is set at runtime over serial and does not survive a
  reboot/reflash, since it was never written to a persistent network
  config).
  **Real bug found and fixed**: the very first `bootc switch` to the LAN
  registry failed — `ostree is not compiled with libarchive support`.
  meta-oe's `ostree_2026.1.bb` doesn't include `libarchive` in its
  default target `PACKAGECONFIG`, but bootc/ostree-ext needs it to
  import pulled container layers as tar streams; nothing had caught this
  before because the M4–M6 OEQA suite never exercised a real registry
  pull on-target (this was the exact §5.1 stretch-goal gap). Fixed by
  adding `libarchive` to `PACKAGECONFIG:append:class-target` in the
  project's `ostree_%.bbappend`. Because the currently-booted system's
  own (unfixed) ostree binary is what performs the pull/import, the fix
  couldn't be delivered via `bootc upgrade`/`switch` — a one-time manual
  SD reflash was required to bootstrap a working updater onto the board;
  every upgrade since has worked over the network with no further
  reflash.
  Verified after the reflash: `bootc upgrade` with a real content
  difference (a temporary extra package, added via a local.conf-only
  `IMAGE_INSTALL:append:pn-bootc-image-base` override, never committed)
  staged correctly, and after `systemctl reboot` the booted digest
  matched the pushed digest exactly, with the new content present.
  `bootc rollback` + reboot then returned to the exact prior digest, with
  the new content absent, and `bootc status` correctly showed the
  rollback slot pointing at the deployment being replaced each time.
  **M9 closed.** This proves the functional gap behind §5.1's
  `test_bootc_upgrade` stretch goal is not a gap — but that test case
  itself (an automated qemu-based OEQA test, `virtfs`/9p or TCP registry
  serving the guest) is still unwritten; §5.1 is updated accordingly
  rather than marked done.
- **M10 (2026-07-18), hardware-verified**: new `bootc/hardware-testing`
  fragment sets `TEST_TARGET = "simpleremote"` plus placeholder
  `TEST_TARGET_IP`/`TEST_SERVER_IP` (real values via local.conf,
  per-lab, same convention as `BOOTC_DEV_REGISTRY`). Enable it alongside
  `bootc/testing`, which still supplies `TEST_SUITES` and the
  empty-root-password `IMAGE_FEATURES` that `simpleremote` also
  requires. `SimpleRemoteTarget` (oe-core's `targetcontrol.py`) just
  opens an ssh connection to an already-running, already-flashed board —
  no deploy/flash step — so this runs directly against whatever the
  board is currently booted into; no rebuild or reboot needed for M10
  itself.
  **Real (upstream) bug found**: `bitbake bootc-image-base -c testimage`
  failed outright — not from our config, but because
  `get_runtime_paths()` (testimage.bbclass) scans *every* layer's
  `lib/oeqa/runtime/cases/` unconditionally, and meta-raspberrypi's
  `wrynose`-branch `parselogs_rpi.py` throws `NameError: name
  'common_errors' is not defined` at import time — it uses an
  `ignore_errors[machine] = rpi_errors + common_errors` dict pattern
  against a module-level `common_errors` that no longer exists in this
  oe-core's `parselogs.py` (now a flat `cls.ignore_errors = []` class
  attribute, not a dict). This broke test discovery entirely, before
  any of our own tests ran. Worked around with a local edit to the
  fetched `meta-raspberrypi` checkout (both the raspberrypi5 and
  raspberrypi4-64 setups) removing the four dead
  `ignore_errors[...]` lines — **not tracked in git** (`build/` is
  gitignored); this is upstream breakage on a floating branch
  (`wrynose`), not something to carry a permanent local workaround for
  in this project. Re-check if `bitbake-setup init` is ever rerun (fresh
  clone may already have it fixed, or may need the same edit reapplied).
  After the workaround: full suite green against real hardware — `ping`,
  `ssh`, `bootc_status`, `ostree_deployment`, `podman_smoke`,
  `systemd_running` — with the board never rebooting during the run (as
  expected for `simpleremote`). **M10 closed.**
- **M11 (2026-07-18), hardware-verified**: `scripts/rpi5-deploy-test.sh`
  implements the loop design above (build → push → stage → reboot →
  wait-for-login → verify digest → testimage → verdict), plus, specific
  to this no-DHCP direct-Ethernet-cable rig, reassigning the board's
  static IP over serial after every reboot (`RPI5_STATIC_IFACE`/
  `RPI5_STATIC_CIDR` in `rpi-lab.conf`; a no-op if unset, for a rig with
  persistent addressing). On failure: saves a timestamped serial-log
  copy and attempts `bootc rollback` over ssh, but only if a deployment
  was actually staged this run (see bugs below) — never touches the
  board for a failure that happened before that point (e.g. a build
  failure).
  **Three real bugs found by actually running it**, not by inspection:
  (1) the build subshell sourced `oe-init-build-env` (which references
  `BASH_SOURCE`) under `#!/bin/sh` — dash, this host's `/bin/sh` — set
  the shebang to `#!/bin/bash`, since bitbake tooling assumes bash
  regardless of the calling script's own shell; (2) that same sourcing
  failed under `set -u` (`oe-init-build-env` references unset variables)
  — relaxed `nounset` just around the two `. .../init-build-env` calls;
  (3) the first live run's `fail()` unconditionally ran `bootc rollback
  && systemctl reboot`, which fired on a bare build failure that had
  never touched the board — added a `STAGED` guard, set only after
  `bootc upgrade` itself succeeds, and split the `bootc upgrade &&
  systemctl reboot` single-ssh-call into two separate calls (the reboot
  severing the connection was otherwise indistinguishable from upgrade
  itself failing). A fourth issue surfaced running for real rather than
  by reasoning about the code: a fixed `sleep 5` before reassigning the
  serial IP was nowhere near long enough for the board to reach a fresh
  login prompt (U-Boot + kernel + systemd boot took ~40s end to end),
  so the login/IP-assignment characters were sent into the void and the
  run then spent its full 180s ssh-wait budget for nothing (not a real
  hang — the board was sitting at its login prompt the whole time).
  Fixed with `wait_for_serial_login()`, which polls the serial log for a
  fresh `login:`/panic/emergency-mode pattern appearing *after* a byte
  offset captured at reboot time (serial.log is append-only and never
  truncated, so a naive tail-based check risks matching a stale prompt
  left over from a previous boot).
  After all four fixes: a full run — real content change (temporary,
  uncommitted local.conf package addition), fresh digest built, pushed,
  staged, rebooted, IP reassigned, ssh reachable, booted digest verified
  against the pushed digest, and the M10 hardware testimage gate — all
  passed unattended in one script invocation. **M11 closed.**
- **M12 (2026-07-18), close-out**: README (`meta-bootc/README.md`)
  updated with a Raspberry Pi section (quick start, ESP/firmware-FAT
  design summary, the two hardware fragments, pointers to §9/CLAUDE.md
  for detail) and the top summary line now flags RPi5 as
  hardware-verified. The trivial-change demonstration this milestone
  calls for: a real (not throwaway) `os-release.bbappend` adding
  `VARIANT`/`VARIANT_ID="bootc"` — genuinely useful OS identification
  for a bootc-based image, not a test fixture — run through
  `scripts/rpi5-deploy-test.sh` with no manual intervention beyond
  invoking the script. It built, pushed, staged, rebooted, and passed
  the M10 testimage gate unattended; `ssh ... cat /etc/os-release`
  afterward confirmed `VARIANT="bootc"` / `VARIANT_ID=bootc` present on
  the running board. qemux86-64 rebuilt and its full OEQA suite stays
  green (the bbappend is global). **M12 closed — Phase 2 (M7–M12) complete.**

### Additional machine: Raspberry Pi 4B (2026-07-18)

Not part of the M7–M12 milestone sequence (which targets RPi5 hardware
specifically), but added as a second supported board since M7/M8's
groundwork — the `:rpi` overrides driven by `SOC_FAMILY = "rpi"` in
meta-raspberrypi's `rpi-base.inc` — already generalizes to it with no
bbclass logic changes. `machine/raspberrypi4-64` (cortexa72, 64-bit) added
to `bootc-wrynose.conf.json`; the 32-bit `raspberrypi4` variant was
skipped deliberately (older kernel pin, multiconfig build requirement,
weaker fit for the rust/ostree toolchain this project already depends on
everywhere else). Only new machine-specific setting needed:
`BOOTC_KERNEL_ARGS:raspberrypi4-64` uses `console=ttyS0,115200` (RPi4B's
mini-UART, vs RPi5's dedicated `ttyAMA10`). `bitbake bootc-image-base`
for raspberrypi4-64 succeeded with zero warnings; static inspection
confirmed the hybrid GPT/MBR table, `kernel8.img` (SDIMG_KERNELIMAGE)
plus bcm2711 DTBs/overlays on the ESP, no `boot.scr`, and the BLS entry
carrying the right console karg and `fdtdir`. Like M8, physical boot is
unverified — no RPi4B lab config or hardware access yet; the two-board
lab config template (below) anticipates it.

## 10. Phase 3: systemd-sysext support (complete)

Lets a bootc-managed host merge additional files into `/usr` and `/opt`
from separately-built "extension" images (overlayfs, activated by
`systemd-sysext.service` before `basic.target`) — a lighter-weight way to
layer optional content (extra tools, runtimes, libraries, drivers) onto
the base OS than rebuilding and redeploying the entire image.

**Scope decisions**: extensions are baked into the OS image at build time
and update via the existing `bootc upgrade` flow — no separate runtime-
fetched artifact, no new registry-pull tooling. `systemd-sysext` only
merges files; it has no process semantics of its own, so podman (the
proven path since M9) remains the sole way applications actually run —
this phase is scoped to OS-level extension (libraries, runtimes, tools,
drivers), not application execution.

bootc itself (pinned v1.16.4, confirmed via `bootc --help` on real RPi5
hardware) has no native `sysext` subcommand — there's an open,
uncommented, unimplemented upstream proposal (bootc-dev/bootc issue #7,
filed Dec 2022) for a future `bootc sysext add/rm` fetching sysext images
from a registry into `/var/lib/extensions`. That future doesn't exist
yet, so this uses ostree's existing `/etc` merge instead.

**Key design driver**: `bootc-image.bbclass` moves `/var` content to
`/usr/share/factory/var` and reseeds it via a `tmpfiles.d` `C` directive,
which — per `tmpfiles.d(5)` — only copies "if the destination... does
not exist yet or the destination directory is empty," and will not
descend into an already-non-empty destination on a later deploy. Content
seeded under `/var/...` therefore only lands on a from-scratch
deployment; a later `bootc upgrade` to an image with different extension
content would not refresh it. `/etc`, by contrast, goes through ostree's
real three-way merge on every deployment. Build-time-baked extension
content therefore lives under **`/etc/extensions/<name>/`**, not
`/var/lib/extensions/<name>/`, to actually stay in sync with the OS
across upgrades.

### Design

- **`bootc/sysext` fragment** (`meta-bootc/conf/fragments/sysext.conf`):
  `systemd`'s `PACKAGECONFIG[sysext]` isn't in its default feature set
  (confirmed: `systemd-sysext`/`systemd-sysext.service` were both absent
  on our booted RPi5) — the same class of gap M9 found for
  ostree/`libarchive`. `PACKAGECONFIG:append:pn-systemd = " sysext"`,
  scoped to `:pn-systemd` specifically: a first attempt used
  `:class-target` in this *global* fragment, which applied to every
  recipe's `PACKAGECONFIG`, not just systemd's, and broke `base-files`
  (and everything else) with "invalid PACKAGECONFIG(s): sysext" — the
  same shape of scoping mistake M9 made with `IMAGE_PREPROCESS_COMMAND`.
  Enabled by default (`bootc-wrynose.conf.json`'s `oe-fragments`).
  `systemd-sysext.service` auto-activates with no extra enable/preset
  step needed — confirmed via the OEQA suite passing with no manual
  intervention.
- **`bootc-sysext-image.bbclass`**: shapes a rootfs into a systemd-sysext
  extension image — a plain directory (no squashfs/erofs/dm-verity yet,
  mirroring composefs' own deferred-hardening status), `ROOTFS_BOOTSTRAP_INSTALL
  = ""` and `IMAGE_FSTYPES = "tar"` (same shape as `BOOTC_INITRAMFS_IMAGE`'s
  cross-recipe artifact), and generates `/usr/lib/extension-release.d/extension-release.<name>`
  from the same `${DISTRO}`/`${DISTRO_VERSION}` globals `os-release.bb`
  itself uses — guarantees ID/VERSION_ID agreement with the base image's
  own `/etc/os-release` with zero cross-recipe parsing.
  `BOOTC_SYSEXT_NAME` defaults to `${PN}`; a first attempt overrode it to
  a name different from the recipe name, which broke the `systemd-sysext`
  requirement that the `/etc/extensions/<name>` directory name match the
  `extension-release.<name>` suffix exactly (the consuming side stages
  content under the *recipe* name, not `BOOTC_SYSEXT_NAME`, so the two
  must agree) — fixed by leaving the default alone.
  Validates the rootfs contains nothing outside `/usr`,`/opt` that would
  be silently dropped by `systemd-sysext`, with two carve-outs found by
  actually building on two different machines: usrmerge compatibility
  symlinks (`bin`/`sbin`/`lib` → `usr/...`, harmless — their *targets*
  are the real, merged content), and machine/package-postprocess
  boilerplate under `/etc` (`image.bbclass`'s own version/timestamp/
  machine-id stamps, `ldconfig`'s cache/conf for any ELF binary,
  meta-raspberrypi's `rpi_generate_sysctl_config` on RPi machines) — an
  exhaustive allowlist of these would grow forever as more
  machines/packages get added, so `/etc` content is a build warning, not
  a fatal error; anything outside `/usr`,`/opt`,`/etc` still fails the
  build, since there's no known legitimate reason for it to be there.
- **Consumption** (`bootc-image.bbclass`): new `BOOTC_SYSEXT_IMAGES`
  (space-separated recipe names) drives `do_image[depends]` on each
  named recipe's `do_image_complete`, then untars
  `${DEPLOY_DIR_IMAGE}/<name>-${MACHINE}.rootfs.tar` (the actual deployed
  filename — `BOOTC_INITRAMFS_IMAGE`'s `.cpio.gz` convention doesn't
  carry the `.rootfs` infix, a wrong assumption caught by the first
  build attempt) into `${IMAGE_ROOTFS}/etc/extensions/<name>/`.
- **Reference extension**: `bootc-sysext-example` installs `tree` (proven
  to build cleanly on both machines during M9/M11 testing this session,
  and never installed by `bootc-image-base` itself, so its presence
  after boot unambiguously confirms the merge worked). Wired in via
  `BOOTC_SYSEXT_IMAGES:append = " bootc-sysext-example"` on
  `bootc-image-base`.
- **OEQA**: `meta-bootc/lib/oeqa/runtime/cases/sysext.py`, added to
  `bootc/testing`'s `TEST_SUITES` — `systemd-sysext status` shows
  `bootc-sysext-example` merged, and `/usr/bin/tree` is present and
  executable.

### Verified

qemux86-64: built with zero warnings; static inspection (`debugfs`)
confirmed `/etc/extensions/bootc-sysext-example/` with a matching
`extension-release.bootc-sysext-example` (`ID=nodistro`,
`VERSION_ID=nodistro.0`) and `usr/bin/tree` present, before ever booting
it. Full OEQA suite green in QEMU, including both new `sysext` cases.

RPi5 (2026-07-19), hardware-verified via `scripts/rpi5-deploy-test.sh`
run unattended end to end: build → push → `bootc upgrade` → reboot →
verify booted digest → the M10 hardware testimage gate (including
`sysext.py`) — all passed with no manual intervention. Confirmed live on
the board afterward: `systemd-sysext status` shows `bootc-sysext-example`
merged into `/usr`, `tree --version` runs, and `bootc status` shows the
expected digest — surviving a real network upgrade/reboot cycle, not
just a fresh flash.

### Developer-tools extension catalogue (2026-07-19)

Thematic sysext bundles giving embedded developers on-hardware
development and debugging tools without fattening the minimal base
image. Bundled by workflow (each extension is one overlay mount and one
`/etc/extensions/` entry, so a handful of bundles beats one-per-tool).
All packages verified present in the pinned layers. All seven bundles
are **implemented** (wave 1: 1–3 on 2026-07-19, wave 2: 4–7 the same
day), wired into `bootc-image-base`, and covered by `sysext.py` OEQA
cases asserting each bundle's marquee tool merges *and executes*:

| # | Extension | Contents | Purpose / notes |
|---|---|---|---|
| 1 | `sysext-debug` | strace ltrace gdb gdbserver file binutils elfutils(+binutils) | syscall/library tracing, native + remote debugging, binary inspection |
| 2 | `sysext-hw-bringup` | i2c-tools libgpiod-tools devmem2 can-utils evtest usbutils pciutils dtc mtd-utils | bus/pin poking, device enumeration, running-devicetree decompilation |
| 3 | `sysext-shell-comfort` | vim tmux less rsync | serial/ssh session quality of life (tree stays exclusive to bootc-sysext-example so that extension's merge proof remains unambiguous) |
| 4 | `sysext-net-debug` | tcpdump ethtool iperf3 socat mtr | capture, PHY/link diagnostics, throughput, path analysis (nmap/tcpreplay deliberately left out as heavier optional adds) |
| 5 | `sysext-storage` | mmc-utils nvme-cli smartmontools fio hdparm memtester | eMMC/SD/NVMe health, SMART, I/O benchmarking, RAM testing |
| 6 | `sysext-trace-perf` | perf trace-cmd sysstat htop powertop stress-ng | **kernel-locked**: perf is built from the kernel recipe; safe here because extensions update atomically with the kernel via `bootc upgrade`, but this bundle is not reusable across images with different kernels |
| 7 | `sysext-python` | python3 python3-modules | on-target scripting; tens of MB, which is exactly why it is an extension and not base-image content |

Deliberately out of catalogue: `packagegroup-core-buildessential`
(on-target gcc/make works but is SDK-sized — its own clearly-labeled
extension if ever wanted) and a debug-symbols extension carrying the
base image's `-dbg` packages (valuable for on-target gdb, but must
match the exact base build — a separate experiment). No SPI tools: no
spi-tools recipe exists in the pinned layers.

Sizing note: extensions ship inside the OS image (`/etc/extensions/`),
so every bundle fattens the OCI artifact and each upgrade download —
rough costs: debug ~40–60 MB, trace-perf ~30 MB, net ~15 MB,
hw-bringup ~10 MB, storage ~15 MB, shell-comfort ~35 MB (vim
dominates), python ~50 MB+.

## 11. Open questions (non-blocking, defaults chosen)

1. **DISTRO**: nodistro with config fragments (default) vs a tiny `bootc-os`
   distro conf in the layer. Default: fragments, to stay closest to the
   upstream bitbake-setup example.
2. **Image compression**: ship `.wic` raw + qcow2 conversion (default) or raw only.
3. **BOOTC_IMAGE_REFERENCE default**: local `oci-archive:` path (default) vs a
   placeholder registry URL.
