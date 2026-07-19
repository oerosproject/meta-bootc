SUMMARY = "Reference bootc image: systemd, bootc, ostree and podman"
DESCRIPTION = "A reference bootable-container image. Produces a \
bootc-compatible OCI container image and a UEFI disk image whose root \
filesystem is an ostree deployment upgradable via bootc."

LICENSE = "MIT"

inherit core-image bootc-oci-image bootc-disk-image

# testimage connects over ssh
IMAGE_FEATURES += "ssh-server-openssh"

IMAGE_INSTALL = "\
    packagegroup-core-boot \
    kernel-image \
    kernel-modules \
    bootc \
    bootc-growfs \
    ostree \
    podman \
    e2fsprogs-e2fsck \
    dosfstools \
    ${CORE_IMAGE_EXTRA_INSTALL} \
"

# bootc runtime tests exercise podman; give the image a bit of headroom
IMAGE_ROOTFS_EXTRA_SPACE = "524288"

# Reference systemd-sysext extension, baked into /etc/extensions/ (see
# bootc-image.bbclass); requires the bootc/sysext fragment for
# systemd-sysext itself to exist on the target.
BOOTC_SYSEXT_IMAGES:append = " bootc-sysext-example"

# RPi: DTBs belong in the image so ostree stages them with the kernel
# (/usr/lib/modules/<kver>/dtb, see bootc-image.bbclass)
IMAGE_INSTALL:append:rpi = " kernel-devicetree"
