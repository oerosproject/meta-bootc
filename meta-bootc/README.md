# meta-bootc

bootc (bootable containers) support for the Yocto Project / OpenEmbedded,
targeting the **wrynose** release series with the container stack from
**meta-virtualization**.

The layer provides:

- a recipe for [bootc](https://github.com/bootc-dev/bootc) (transactional,
  in-place OS updates via OCI container images)
- `bootc-oci-image.bbclass` — turns an image recipe's rootfs into a
  bootc-compatible OCI container image (the upgrade source of truth)
- `bootc-disk-image.bbclass` — produces a bootable UEFI disk image (wic)
  whose root filesystem is an ostree deployment that bootc recognizes and
  can upgrade
- `bootc-image-base` — a reference image (systemd + bootc + ostree + podman)
- an initramfs (`bootc-initramfs` + `initramfs-module-ostree`) that pivots
  into ostree deployments
- OEQA runtime tests, run in QEMU via `bitbake bootc-image-base -c testimage`

Any UEFI MACHINE should be able to use the classes; **qemux86-64** is the
reference and continuously tested target.

## Quick start (bitbake-setup)

The parent repository carries `bootc-wrynose.conf.json`, a
[bitbake-setup](https://docs.yoctoproject.org/bitbake/bitbake-user-manual/bitbake-user-manual-environment-setup.html)
configuration that pins bitbake, openembedded-core, meta-openembedded and
meta-virtualization to wrynose and enables this layer plus the needed
configuration fragments:

```sh
git clone https://git.openembedded.org/bitbake -b 2.18
./bitbake/bin/bitbake-setup init /path/to/yocto-bootc/bootc-wrynose.conf.json \
    bootc machine/qemux86-64
source <top-dir>/bootc-qemux86-64/build/init-build-env

bitbake bootc-image-base
```

Artifacts land in `tmp/deploy/images/qemux86-64/`:

| Artifact | Purpose |
|---|---|
| `bootc-image-base-latest-oci` (dir) / `bootc-image-base-latest-oci.tar` | bootc-compatible OCI image; push with skopeo, pull with `bootc switch`/`upgrade` |
| `bootc-image-base-qemux86-64.rootfs.wic` (+ `.wic.qcow2`) | bootable UEFI disk image (ESP + ostree sysroot) |

Push the OCI image to a registry with:

```sh
skopeo copy oci:tmp/deploy/images/qemux86-64/bootc-image-base-latest-oci:latest \
    docker://registry.example.com/bootc-image-base:latest
```

## Running in QEMU

```sh
runqemu bootc-image-base wic ovmf nographic slirp
# or
../meta-bootc/scripts/run-bootc-qemu.sh bootc-image-base slirp
```

(`slirp` avoids needing root for tap networking.)

## Automated tests

```sh
bitbake bootc-image-base -c testimage
```

Boots the wic image under OVMF and runs the `bootc` OEQA suite: systemd
state, ostree deployment checks, `bootc status`, and a podman smoke test.

## Using the classes in your own image

```bitbake
inherit core-image bootc-oci-image bootc-disk-image

IMAGE_INSTALL = "packagegroup-core-boot kernel-image kernel-modules bootc ostree ..."
```

Key variables (see the classes for the full list):

| Variable | Default | Meaning |
|---|---|---|
| `BOOTC_OSNAME` | `yocto` | ostree stateroot name |
| `BOOTC_IMAGE_REFERENCE` | `ostree-unverified-registry:localhost:5000/${IMAGE_BASENAME}:latest` | container image reference recorded in the deployment origin; point it at the registry you publish the OCI artifact to |
| `BOOTC_KERNEL_ARGS` | `rw rootwait console=ttyS0,115200 console=tty0` | kargs baked into the boot loader entries |
| `BOOTC_ROOT_LABEL` | `otaroot` | root partition filesystem label |
| `BOOTC_INITRAMFS_IMAGE` | `bootc-initramfs` | initramfs image bundled next to the kernel |

## Porting to another MACHINE

The classes assume UEFI boot (grub-efi) and wic. For a new machine:

1. Make sure the machine boots UEFI and builds `grub-efi` (`efi` in
   `MACHINE_FEATURES`).
2. Check `bootc-efi.wks.in` suits the machine's storage; override
   `WKS_FILE` if not.
3. Override `BOOTC_KERNEL_ARGS` for the machine's console/rootwait needs.

## Upgrade workflow

1. Build a new version of the image; push the OCI artifact:
   `skopeo copy oci-archive:<image>.oci-image.tar docker://<registry>/<name>:latest`
2. On the device: `bootc upgrade` (or the `bootc-fetch-apply-updates.timer`),
   then reboot into the new deployment.

## Dependencies

- openembedded-core (wrynose)
- meta-openembedded: meta-oe, meta-python, meta-networking, meta-filesystems (wrynose)
- meta-virtualization (wrynose)

## License

MIT (see COPYING.MIT in openembedded-core for the layer metadata); bootc
itself is Apache-2.0 OR MIT.
