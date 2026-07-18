SUMMARY = "Initramfs for booting ostree/bootc deployments"
DESCRIPTION = "Small initramfs-framework based initramfs that mounts the \
physical sysroot and pivots into the ostree deployment selected by the \
ostree= kernel argument. Bundled into bootc images as \
/usr/lib/modules/<kver>/initramfs.img."

INITRAMFS_SCRIPTS ?= "\
    initramfs-framework-base \
    initramfs-module-udev \
    initramfs-module-rootfs \
    initramfs-module-ostree \
"

PACKAGE_INSTALL = "${INITRAMFS_SCRIPTS} ${VIRTUAL-RUNTIME_base-utils} udev base-passwd"

# Do not pollute the initrd image with rootfs features
IMAGE_FEATURES = ""

# Don't allow the initramfs to contain a kernel
PACKAGE_EXCLUDE = "kernel-image-*"

IMAGE_NAME_SUFFIX ?= ""
IMAGE_LINGUAS = ""

LICENSE = "MIT"

IMAGE_FSTYPES = "${INITRAMFS_FSTYPES}"
inherit core-image

IMAGE_ROOTFS_SIZE = "8192"
IMAGE_ROOTFS_EXTRA_SPACE = "0"
