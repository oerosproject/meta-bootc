# Getting started: Yocto + bootc + systemd-sysext

This guide walks you through building bootable-container operating system
images with the Yocto Project, updating them transactionally with
[bootc](https://github.com/bootc-dev/bootc), and layering optional content
onto them with [systemd-sysext](https://www.freedesktop.org/software/systemd/man/latest/systemd-sysext.html).
It is written for two audiences at once:

- **Yocto/OpenEmbedded developers** who know bitbake but are new to the
  bootable-containers model, and
- **container developers** who know podman/OCI images but are new to Yocto.

Everything here uses this repository's `meta-bootc` layer and its reference
image, `bootc-image-base`, targeting the Yocto **wrynose** release series.
`SPEC.md` in the repository root is the authoritative design document; this
guide is the practical walkthrough.

---

## 1. Overview: the model and the tools

### The big idea

Traditionally, a Yocto build produces a disk image, and updating a device
means reflashing it (or bolting on a separate update system). bootc inverts
this: **an OCI container image containing a full OS is the source of
truth**. The container image carries the kernel (at
`/usr/lib/modules/<version>/vmlinuz`), systemd, and everything else. A disk
image is just the *physical instantiation* of that container. At runtime,
`bootc upgrade` pulls a newer version of the container image from a
registry and stages it as a new [ostree](https://ostreedev.github.io/ostree/)
deployment; a reboot lands on it atomically, and `bootc rollback` returns
to the previous one. OS updates become as routine as `podman pull`.

On top of that base OS, two mechanisms layer additional content:

- **Application containers** run under **podman**, exactly as on any other
  Linux host. This is how applications *execute* on a bootc system.
- **systemd-sysext extension images** merge additional files into `/usr`
  and `/opt` via an overlay, activated early in boot. This is how you
  extend the *OS itself* — extra tools, runtimes, libraries, drivers —
  without rebuilding the whole base image. sysext only merges files; it
  has no process/service semantics of its own.

### The tools involved

| Tool | Role here |
|---|---|
| **bitbake / bitbake-setup** | Yocto's build engine, and the newer official tool that sets up a pinned, reproducible build environment from a JSON config (`bootc-wrynose.conf.json`) |
| **meta-bootc** | This repository's layer: the `bootc` recipe, image classes, reference images, config fragments, and OEQA tests |
| **bootc** (v1.16.4) | On-target CLI: `bootc status` / `upgrade` / `switch` / `rollback` — transactional OS updates from OCI images |
| **ostree** | The on-disk mechanism underneath bootc: content-addressed OS trees, atomic deployments, three-way `/etc` merge |
| **wic** | Yocto's disk-image assembler; builds the bootable UEFI disk image (ESP + ostree root partition) |
| **skopeo** | Copies OCI images between stores — used to push build artifacts to a registry |
| **podman** | Runs application containers on the target (netavark/aardvark-dns/crun stack from meta-virtualization) |
| **systemd-sysext** | Merges extension images into `/usr` and `/opt` before `basic.target` |

### What a build produces

Each image build yields **two artifacts from the same rootfs**:

1. an **OCI container image** (`bootc-oci-image.bbclass`) — the upgrade
   source of truth you push to a registry, and
2. a **bootable UEFI disk image** (`bootc-disk-image.bbclass`, wic) — an
   ESP plus an ostree root partition whose deployment *origin* points at
   (1), so the booted system knows where to pull upgrades from.

You flash the disk image once; every update after that flows through the
registry.

Supported machines: **qemux86-64** (reference, continuously tested under
OVMF/UEFI), **raspberrypi5** (hardware-verified end to end),
**raspberrypi4-64** (build-verified), plus best-effort qemuarm64 and
qemuriscv64.

---

## 2. Setting up the build environment

The environment is managed by **bitbake-setup** (not the pip package —
that one is outdated; use a git clone). `bootc-wrynose.conf.json` pins
bitbake 2.18, openembedded-core, meta-openembedded, meta-virtualization,
and meta-raspberrypi to wrynose, adds `meta-bootc`, and enables the
default config fragments (`bootc/base`, `bootc/testing`, `bootc/rm-work`,
`bootc/sysext`).

```sh
git clone https://git.openembedded.org/bitbake -b 2.18

# Create a setup for a machine (run from the yocto-bootc repo root):
./bitbake/bin/bitbake-setup \
  --setting default top-dir-prefix $PWD --setting default top-dir-name build \
  init --non-interactive ./bootc-wrynose.conf.json bootc machine/qemux86-64
```

Substitute `machine/raspberrypi5` or `machine/raspberrypi4-64` for the
Raspberry Pi boards. Each machine gets its own setup under `build/`; enter
one by sourcing its init script:

```sh
source build/bootc-qemux86-64/build/init-build-env
```

Practical notes:

- **Disk space**: a full build (rust toolchain + container stack +
  systemd) needs on the order of 50–70 GB. `rm_work` is enabled by
  default via the `bootc/rm-work` fragment; check `df -h` before large
  builds, and share `downloads/` and sstate between machine setups.
- Init is **systemd** (bootc requires it). The distro is `nodistro` with
  config fragments, matching the upstream bitbake-setup example.

---

## 3. Basic commands

All from inside a sourced setup:

```sh
bitbake bootc-image-base                 # build: OCI image + wic disk image
bitbake bootc-image-base -c testimage    # boot in QEMU (OVMF) and run the OEQA suite
runqemu bootc-image-base wic ovmf nographic slirp   # interactive QEMU boot
../meta-bootc/scripts/run-bootc-qemu.sh bootc-image-base slirp  # same, with sane defaults
```

Artifacts land in `tmp/deploy/images/<machine>/`:

| Artifact | Purpose |
|---|---|
| `bootc-image-base-latest-oci` (dir) and `...-oci.tar` | bootc-compatible OCI image — push to a registry; the target pulls it via `bootc upgrade`/`switch` |
| `bootc-image-base-<machine>.rootfs.wic` (+ `.wic.qcow2`) | bootable UEFI disk image — flash once (SD card, USB, VM disk) |

Publish the OCI image to a registry with skopeo:

```sh
skopeo copy oci:tmp/deploy/images/qemux86-64/bootc-image-base-latest-oci:latest \
    docker://registry.example.com/bootc-image-base:latest
```

For a LAN dev registry (plain HTTP), `scripts/bootc-push.sh` wraps this
with `--dest-tls-verify=false`, reading the registry address from
`rpi-lab.conf`.

### On the booted target

```sh
bootc status                  # what's booted, what's staged, the rollback slot
bootc status --format json    # machine-readable (digest checks in CI)
bootc upgrade                 # pull + stage the newer image from the origin registry
bootc switch <registry>/<image>:<tag>   # change which image the system tracks
systemctl reboot              # activate the staged deployment
bootc rollback                # queue the previous deployment for next boot

systemd-sysext status         # which extensions are merged
ostree admin status           # the underlying ostree deployments
podman run --rm <image> ...   # applications run here, as on any Linux host
```

A typical upgrade cycle is: build → `skopeo copy` (push) →
`ssh root@target bootc upgrade` → reboot → verify with
`bootc status`. The `bootc-fetch-apply-updates.timer` systemd unit can
automate the pull on-device if enabled.

---

## 4. OS container images for bootc

The reference OS image is
[`bootc-image-base`](../meta-bootc/recipes-bootc/images/bootc-image-base.bb):
systemd + bootc + ostree + podman + an ssh server, inheriting both image
classes. Use it as-is to evaluate the stack, or as the starting point for
your own image.

What the classes do to a normal Yocto rootfs, briefly:

- **`bootc-oci-image.bbclass`** enforces bootc conventions — kernel and
  initramfs relocated to `/usr/lib/modules/<version>/`, no baked
  machine-id, `/var` content moved to systemd-tmpfiles factory defaults —
  commits the tree into an ostree repo, and wraps the commit as an OCI
  image with the metadata bootc requires (`containers.bootc=1`,
  `ostree.bootable`, manifest/image-config commit metadata).
- **`bootc-disk-image.bbclass`** performs, at build time with host tools,
  what `bootc install to-filesystem` would do on-target: an ostree
  deployment with the three-way `/etc` merge, boot-loader entries (BLS →
  grub), and an origin file whose `container-image-reference` points at
  your registry — then wic assembles ESP + root partition into the final
  disk image.

The origin reference is the one variable you must get right for upgrades
to work: **`BOOTC_IMAGE_REFERENCE`** must name the registry location you
actually publish to (default:
`ostree-unverified-registry:localhost:5000/${IMAGE_BASENAME}:latest`).
Note `localhost` resolves on the *device*, not your build host — for a LAN
registry, set it to the build host's address (the `bootc/dev-registry`
fragment does this and marks the registry as insecure-HTTP for dev use —
see §6).

### Template: your own bootc OS image

```bitbake
# recipes-bootc/images/my-os-image.bb
SUMMARY = "My bootc-managed OS image"
LICENSE = "MIT"

inherit core-image bootc-oci-image bootc-disk-image

IMAGE_FEATURES += "ssh-server-openssh"

IMAGE_INSTALL = "\
    packagegroup-core-boot \
    kernel-image \
    kernel-modules \
    bootc \
    ostree \
    podman \
    e2fsprogs-e2fsck \
    dosfstools \
    ${CORE_IMAGE_EXTRA_INSTALL} \
"

# Point the deployment origin at the registry you publish to:
BOOTC_IMAGE_REFERENCE = "ostree-unverified-registry:registry.example.com/my-os-image:latest"

# RPi machines: DTBs ship in the image so ostree stages them with the kernel
IMAGE_INSTALL:append:rpi = " kernel-devicetree"
```

Key variables (see the classes for the full list):

| Variable | Default | Meaning |
|---|---|---|
| `BOOTC_OSNAME` | `yocto` | ostree stateroot name |
| `BOOTC_IMAGE_REFERENCE` | `ostree-unverified-registry:localhost:5000/${IMAGE_BASENAME}:latest` | container reference recorded in the deployment origin — where `bootc upgrade` pulls from |
| `BOOTC_KERNEL_ARGS` | `rw rootwait console=ttyS0,115200 console=tty0` | kernel args baked into the boot-loader entries (machine-overridable) |
| `BOOTC_ROOT_LABEL` | `otaroot` | root partition filesystem label |
| `BOOTC_INITRAMFS_IMAGE` | `bootc-initramfs` | initramfs image bundled next to the kernel |
| `BOOTC_SYSEXT_IMAGES` | (empty) | space-separated sysext image recipes to bake in (§5) |

### Porting to another MACHINE

The classes assume UEFI + grub-efi + wic; kernel/DTB specifics stay in
normal machine config. For a new machine: ensure it boots UEFI and builds
grub-efi (`efi` in `MACHINE_FEATURES`), check `bootc-efi.wks.in` suits its
storage (override `WKS_FILE` if not), and override `BOOTC_KERNEL_ARGS`
for its console. The Raspberry Pi machines show the pattern for boards
without native UEFI: U-Boot in EFI mode loads grub-efi, and the wic ESP
doubles as the RPi firmware FAT partition — see `SPEC.md` §9.

### Application containers (podman)

Applications on a bootc host run as ordinary OCI containers under podman —
nothing bootc-specific about them. Build them with any container tooling
(Containerfile + podman/buildah, or Yocto's own container-image support in
meta-virtualization), publish them to your registry, and run them with
`podman run` or, more durably, as systemd-managed services (e.g. quadlet
`.container` units). The OEQA suite's podman smoke test
(`podman run --rm <local oci-archive> true`) is the minimal proof the
runtime stack works on the image.

---

## 5. Extension images for systemd-sysext

Where podman containers are for *running applications*, sysext extensions
are for *extending the OS image itself*: extra CLI tools, language
runtimes, shared libraries, out-of-tree drivers — content that must live
in the host's `/usr` or `/opt` rather than inside a container.

How it works in this stack:

- An extension is built by its own image recipe inheriting
  [`bootc-sysext-image.bbclass`](../meta-bootc/classes-recipe/bootc-sysext-image.bbclass):
  a content-only rootfs (no kernel, no init) restricted to `/usr` and
  `/opt`, plus the `extension-release.<name>` file systemd-sysext requires
  for ID/VERSION_ID compatibility matching against the host's
  `/etc/os-release` (generated automatically from the same distro globals,
  so they always agree).
- The base image lists extensions in **`BOOTC_SYSEXT_IMAGES`**; the build
  bakes each one into **`/etc/extensions/<name>/`** in the OS image.
- On boot, `systemd-sysext.service` overlays every extension's `/usr` and
  `/opt` onto the host's before `basic.target`. `systemd-sysext status`
  shows what's merged.

Two design points worth understanding:

- **Extensions live in `/etc/extensions`, not `/var/lib/extensions`.**
  This is deliberate: in the bootc model `/var` is machine-local state,
  seeded only on first deployment and never refreshed by upgrades —
  content there would go stale. `/etc` goes through ostree's real
  three-way merge on *every* deployment, so extension content baked there
  stays in sync with the OS across `bootc upgrade`.
- **Updates flow through `bootc upgrade`.** Extensions are baked into the
  OS image at build time; there is no separate runtime fetch channel for
  them in this iteration (see §8). The win is build-time modularity — a
  separately-built, reusable unit of OS content — not runtime delivery.

Requirements: the `bootc/sysext` fragment must be enabled (it is by
default in this repo's config; it adds the `sysext` PACKAGECONFIG to
systemd, which is *not* in systemd's default feature set), and the
extension's directory name must match its `extension-release.<name>`
suffix — both default to the recipe name, so leave `BOOTC_SYSEXT_NAME`
alone.

### Example: the reference extension

[`bootc-sysext-example`](../meta-bootc/recipes-bootc/sysext/bootc-sysext-example.bb)
merges the `tree` utility into `/usr`. `bootc-image-base` includes it via
`BOOTC_SYSEXT_IMAGES:append = " bootc-sysext-example"`. On a booted
system:

```sh
$ systemd-sysext status
HIERARCHY EXTENSIONS          SINCE
/opt      none                -
/usr      bootc-sysext-example ...

$ tree --version    # present only because the extension merged
```

Since `bootc-image-base` never installs `tree` itself, its presence
unambiguously proves the merge worked — a pattern worth copying when you
add your own extensions.

Beyond the example, the layer ships a catalogue of seven developer-tools
extensions (wired into `bootc-image-base` by default): `sysext-debug`
(strace/ltrace/gdb/binutils/elfutils), `sysext-hw-bringup`
(i2c-tools/libgpiod-tools/devmem2/can-utils/evtest/usbutils/pciutils/
dtc/mtd-utils), `sysext-shell-comfort` (vim/tmux/less/rsync),
`sysext-net-debug` (tcpdump/ethtool/iperf3/socat/mtr), `sysext-storage`
(mmc-utils/nvme-cli/smartmontools/fio/hdparm/memtester),
`sysext-trace-perf` (perf/trace-cmd/sysstat/htop/powertop/stress-ng —
kernel-locked, see SPEC) and `sysext-python` (python3 + modules). See
SPEC.md §10 for the full catalogue notes and caveats.

### Template: your own sysext extension

```bitbake
# recipes-bootc/sysext/my-extension.bb
SUMMARY = "Development tools sysext extension"
LICENSE = "MIT"

inherit bootc-sysext-image

# Only /usr and /opt content merges; anything else fails the build
# (with an advisory warning for unavoidable /etc boilerplate).
IMAGE_INSTALL = "strace ltrace gdb"
```

Then in your OS image recipe:

```bitbake
BOOTC_SYSEXT_IMAGES:append = " my-extension"
```

Rebuild the OS image, push, `bootc upgrade`, reboot — the new extension
content arrives with the deployment.

The class validates the rootfs at build time: content outside
`/usr`/`/opt`/`/etc` fails the build (it would be silently ignored at
runtime); `/etc` content warns (image-machinery boilerplate is expected
there); usrmerge symlinks are allowed. Keep extensions to file content
only — services, users, and other system configuration belong in the base
image or in podman workloads.

---

## 6. The hardware lab: registry, lab config, and getting images onto boards

Everything in §3–§5 works entirely in QEMU. Deploying to real boards adds
three pieces of infrastructure on the build host: a **local OCI registry**
the boards pull from, a **lab configuration file** describing your rig,
and (optionally) serial + power control for unattended testing.

### 6.1 Lab configuration: `rpi-lab.conf`

All host-specific rig settings live in one file, `rpi-lab.conf`, at the
repository root. It is **git-ignored** — the values describe *your* build
host and wiring, not the project. Every script (`bootc-push.sh`,
`rpi5-deploy-test.sh`) sources it. Template:

```sh
# Shared by all boards: host:port of the plain-HTTP dev registry,
# reachable from the boards (bind it to the lab-facing interface).
REGISTRY=192.168.99.1:5000

# Per-board settings, prefixed RPI5_/RPI4_; scripts pick the prefix
# matching the MACHINE they were built for.
RPI5_HOST=192.168.99.2            # ssh target (root)
RPI5_SERIAL_DEV=/dev/ttyACM0      # debug-UART serial adapter on the host
RPI5_POWER_OFF_CMD=               # e.g. a curl to a smart plug / PDU outlet
RPI5_POWER_ON_CMD=                # leave empty if power-cycling is manual

# Only for a direct-Ethernet, no-DHCP rig (see below): the address to
# (re)assign over serial after every reboot. Leave unset if your boards
# get persistent addresses (DHCP or static-in-image).
RPI5_STATIC_IFACE=eth0
RPI5_STATIC_CIDR=192.168.99.2/24

RPI4_HOST=
RPI4_SERIAL_DEV=
RPI4_POWER_OFF_CMD=
RPI4_POWER_ON_CMD=
```

Two config fragments carry the lab settings into the *build* (both have
placeholder defaults meant to be overridden in the setup's `local.conf`):

| Fragment | What it does | Override in `local.conf` |
|---|---|---|
| `bootc/dev-registry` | points `BOOTC_IMAGE_REFERENCE` at the LAN registry and bakes `/etc/containers/registries.conf.d/999-bootc-dev.conf` into the image, marking that registry `insecure = true` (plain HTTP) | `BOOTC_DEV_REGISTRY = "192.168.99.1:5000"` |
| `bootc/hardware-testing` | switches OEQA to `TEST_TARGET = "simpleremote"` — the suite connects to an already-running board over ssh instead of booting QEMU (enable alongside `bootc/testing`) | `TEST_TARGET_IP = "192.168.99.2"`, `TEST_SERVER_IP = "192.168.99.1"` |

The baked `registries.conf.d` entry is read by every containers-image
consumer on the target — bootc, skopeo, *and podman* — so nothing on the
board needs per-command TLS flags for the dev registry. This is a
development convenience for an isolated lab link; don't point production
images at a plain-HTTP registry.

Rig topologies: the simple case is board and build host on the same LAN
with DHCP. This project's reference rig is the sparser case — a **direct
Ethernet cable, statically addressed point-to-point, no DHCP, board has
no internet access** — which has two consequences: the board's IP is
assigned at runtime over serial (`ip addr add 192.168.99.2/24 dev eth0`)
and does **not** survive a reboot or reflash, and the LAN registry is the
board's *only* source of container images, so anything the board needs
must be mirrored through it (§6.3). Serial capture
(`socat $SERIAL_DEV,b115200,raw - >> serial.log`) is the ground truth for
boot failures — ssh silence alone is ambiguous. `CLAUDE.md` documents the
day-to-day quirks of this rig (NetworkManager link drops on the host
side, first-command character loss on a settling getty, stale `login:`
prompts in an append-only serial log).

### 6.2 Starting the local registry

The registry is the stock `registry:2` container, run once on the build
host and bound to the lab-facing interface:

```sh
docker run -d --name bootc-dev-registry --restart unless-stopped \
    -p 192.168.99.1:5000:5000 \
    -v bootc-registry:/var/lib/registry \
    registry:2
```

(`podman run` takes the same arguments. Binding to the lab interface's IP
rather than `0.0.0.0` keeps the unauthenticated registry off your other
networks. The named volume keeps pushed images across container
recreation; without it, removing the container empties the registry —
harmless, since everything in it can be re-pushed.)

`--restart unless-stopped` makes it survive reboots, so this is a
one-time step. Verify it's up, and see what it holds, from either end of
the link:

```sh
curl http://192.168.99.1:5000/v2/_catalog
curl http://192.168.99.1:5000/v2/bootc-image-base/tags/list
```

### 6.3 Populating the registry

**Your built OS images** — push the OCI artifact from the deploy
directory. The helper reads `REGISTRY` from `rpi-lab.conf`:

```sh
scripts/bootc-push.sh raspberrypi5                  # bootc-image-base by default
scripts/bootc-push.sh raspberrypi5 my-os-image      # or any bootc image recipe
```

which is equivalent to:

```sh
skopeo copy --dest-tls-verify=false \
    oci:build/bootc-raspberrypi5/build/tmp/deploy/images/raspberrypi5/bootc-image-base-latest-oci:latest \
    docker://192.168.99.1:5000/bootc-image-base:latest
```

(`--dest-tls-verify=false` is needed because the dev registry is plain
HTTP; the *build host* has no `registries.conf.d` entry for it — only the
target image does.)

**External application images** — mirror them from a public registry into
the lab registry with skopeo. This is how boards on an isolated link get
podman workload images. Two things to get right: copy from the *build
host* (which has internet), and keep the architecture the **board**
needs, not the build host's:

```sh
# Mirror a multi-arch image wholesale (simplest — keeps every arch):
skopeo copy --all --dest-tls-verify=false \
    docker://docker.io/library/alpine:latest \
    docker://192.168.99.1:5000/alpine:latest

# Or mirror just the board's architecture:
skopeo copy --override-arch arm64 --override-os linux --dest-tls-verify=false \
    docker://docker.io/library/busybox:latest \
    docker://192.168.99.1:5000/busybox:latest
```

Without `--all` or `--override-arch`, skopeo resolves a multi-arch
manifest to the *host's* platform (x86-64), and the board's later
`podman pull` fails with an architecture mismatch.

### 6.4 Downloading images onto the hardware

**OS images** flow through bootc. With the `dev-registry` fragment baked
in, the deployment origin already tracks
`<registry>/<image>:latest`, so on the board:

```sh
bootc upgrade            # pull + stage whatever :latest now points to
systemctl reboot         # activate it
bootc status             # confirm the booted digest matches what you pushed
```

To track a different image or tag than the baked-in origin (a one-time
origin change, no reflash):

```sh
bootc switch 192.168.99.1:5000/my-os-image:latest
systemctl reboot
```

**Application images** flow through podman, straight from the lab
registry — no TLS flags needed on the board thanks to the baked insecure
entry:

```sh
podman pull 192.168.99.1:5000/alpine:latest
podman run --rm 192.168.99.1:5000/alpine:latest uname -m   # → aarch64
```

If you're testing against an image *without* the dev-registry fragment,
add `--tls-verify=false` to `podman pull`, or drop the equivalent
`[[registry]] ... insecure = true` snippet into
`/etc/containers/registries.conf.d/` by hand (it lives in `/etc`, so a
hand-edit persists across upgrades via ostree's three-way merge).

Note the transports differ on purpose: `bootc upgrade` replaces the OS
atomically at the ostree level and needs a reboot; `podman pull` drops
images into `/var/lib/containers` (machine-local state, untouched by OS
upgrades or rollbacks) and needs none.

## 7. Testing

### QEMU (qemux86-64)

```sh
bitbake bootc-image-base -c testimage
```

Boots the wic image under OVMF and runs the OEQA runtime suite from
`meta-bootc/lib/oeqa/runtime/cases/`: systemd reaches a running state,
`bootc status` reports the expected image reference, the ostree deployment
is correct, podman runs a local container, and both sysext checks pass
(`systemd-sysext status` shows the example merged; `/usr/bin/tree` is
executable).

### Real hardware (Raspberry Pi)

With the lab set up as in §6, the same OEQA suite runs against a physical
board over ssh (`TEST_TARGET=simpleremote`, via the
`bootc/hardware-testing` fragment), and `scripts/rpi5-deploy-test.sh`
chains the whole loop unattended: build → push → `bootc upgrade` → reboot
→ verify the booted digest matches the pushed digest → testimage →
verdict, with serial capture and automatic rollback on failure (only if
an upgrade was actually staged that run). See `SPEC.md` §9 and
`CLAUDE.md` for loop internals and failure handling. Note that
`bootc upgrade` only updates OS content — changes to the partition
layout, firmware, U-Boot, or ESP still require a manual reflash.

---

## 8. Current state of development and future work

### What's done (as of 2026-07-19)

- **Phase 1 — core bootc support (complete)**: the bootc v1.16.4 recipe,
  both image classes, the ostree-pivoting initramfs, the reference image,
  OEQA suite, and the bitbake-setup environment — all verified on
  qemux86-64 under OVMF.
- **Phase 2 — Raspberry Pi 5 (complete, hardware-verified)**: U-Boot-EFI →
  grub-efi → BLS → ostree boot chain on real hardware; a LAN-registry
  upgrade/rollback cycle proven on-device; hardware OEQA over ssh; and the
  fully unattended deploy-test loop, demonstrated end to end with a real
  OS change and no manual intervention. Raspberry Pi 4B (64-bit) added as
  a second machine, **build-verified only** — physical boot untested
  pending hardware.
- **Phase 3 — systemd-sysext (complete, hardware-verified)**: the
  extension class, base-image consumption, the reference extension, and
  OEQA coverage — green in QEMU and surviving a real network
  upgrade/reboot cycle on the RPi5.

### Known limitations and gotchas

- **`/var` semantics**: rootfs `/var` content becomes tmpfiles factory
  defaults seeded on first boot only; later upgrades don't refresh it.
  Packages that assume mutable-at-build `/var` content may need care.
- **Target ostree needs `libarchive`** (carried in this layer's
  `ostree_%.bbappend`; not in meta-oe's default PACKAGECONFIG). Without
  it, the first real registry pull on-target fails — and since the broken
  binary is what performs the pull, a device deployed without the fix
  can't upgrade its way out; it needs one manual reflash.
- **podman storage driver**: meta-virtualization's stock `storage.conf`
  selects the `vfs` driver (a build-time compatibility choice), which on
  target makes every pulled layer a full copy of the merged tree below
  it — a multi-layer application image writes many times its real size
  and can fill the disk. meta-bootc now overrides the driver to
  `overlay` for target images (`container-host-config.bbappend`); if a
  deployed board shows `vfs-layers/` under
  `/var/lib/containers/storage`, its image predates the fix — edit
  `/etc/containers/storage.conf` on-device and `podman system reset`.
- **Root partition growth is boot-time, not build-time**: the wic image
  is sized to the rootfs plus `IMAGE_ROOTFS_EXTRA_SPACE` (512 MB by
  default), and the `bootc-growfs` oneshot service in the base image
  grows the root partition and filesystem to fill the physical disk on
  boot (idempotent; preserves the hybrid MBR that Raspberry Pi machines
  boot through, which is why systemd-repart — whose GPT writes clobber
  it — isn't used). Boards flashed with images that predate
  `bootc-growfs` stay at their small baked size until upgraded to an
  image that includes it, or grown by hand.
- **The automated upgrade OEQA test is unwritten**: the upgrade/rollback
  mechanism is proven on real hardware, but a QEMU-based automated
  `test_bootc_upgrade` (serving the image to the guest) hasn't been
  implemented yet.
- **Upstream wrynose breakage in meta-raspberrypi**: its
  `parselogs_rpi.py` currently breaks OEQA test *discovery* for RPi
  setups (testimage scans every layer's cases unconditionally); a local
  untracked edit to the fetched layer is needed — re-check after any
  fresh `bitbake-setup init`. See `SPEC.md` §9 (M10).
- **Extensions are plain directories**: no squashfs/erofs image format or
  dm-verity signing for sysext yet.

### Not in scope yet / future work

- **Runtime-delivered sysext images**: bootc has an open upstream proposal
  (bootc-dev/bootc issue #7) for `bootc sysext add/rm` pulling extensions
  from a registry into `/var/lib/extensions`, but it is unimplemented
  upstream; this project deliberately uses build-time baking through the
  proven `bootc upgrade` path instead. A runtime-independent sysext
  update path is explicit future work.
- **composefs-backed storage** (bootc supports it; plain ostree for now).
- **Legacy BIOS boot** (UEFI only) and **bootupd** (bootloader updates —
  GRUB is installed once at disk-image creation).
- **SecureBoot, disk encryption**, other bootloaders.
- **Building the disk image from the OCI image** with
  `bootc install` / `bootc-image-builder` — requires running the target
  container under privileged podman at build time, which a cross build
  can't do; the disk image is assembled with host tools instead.
- **Extending the hardware loop to Raspberry Pi 4B** once board access
  exists.

For the full design rationale, milestone history, and every implementation
delta, read `SPEC.md`.
