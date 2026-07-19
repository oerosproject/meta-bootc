# Common rootfs preparation for bootc image artifacts.
#
# Reshapes a normal Yocto rootfs to follow the bootc/ostree conventions
# shared by both the OCI container artifact (bootc-oci-image) and the
# bootable disk artifact (bootc-disk-image):
#
#  - kernel and initramfs live in /usr/lib/modules/<kver>/{vmlinuz,initramfs.img}
#  - /boot is an empty mountpoint
#  - /sysroot exists and /ostree -> sysroot/ostree (physical sysroot access)
#  - /var content is moved to /usr/share/factory/var and re-created on first
#    boot through systemd-tmpfiles, since /var is machine-local state in the
#    bootc model
#  - an ostree prepare-root configuration is present

# Name of the ostree stateroot ("osname") used on the deployed system
BOOTC_OSNAME ?= "yocto"

# ostree ref under which the rootfs is committed at build time
BOOTC_OSTREE_REF ?= "${IMAGE_BASENAME}/${MACHINE}"

# The container image reference recorded in the deployment origin; this is
# what 'bootc status' reports and what 'bootc upgrade' pulls from. Point it
# at the registry where the OCI artifact gets published.
BOOTC_IMAGE_REFERENCE ?= "ostree-unverified-registry:localhost:5000/${IMAGE_BASENAME}:latest"

# Image recipe providing the initramfs (must contain the ostree module)
BOOTC_INITRAMFS_IMAGE ?= "bootc-initramfs"

do_image[depends] += "${BOOTC_INITRAMFS_IMAGE}:do_image_complete"

# Space-separated bootc-sysext-image recipe names to bake into this
# image's /etc/extensions/ (see bootc-sysext-image.bbclass). /etc, not
# /var/lib/extensions: ostree's three-way /etc merge means baked-in
# extension content actually updates on 'bootc upgrade', where content
# seeded under /var only lands once, on a from-scratch deployment (see
# the tmpfiles 'C' directive handling below).
BOOTC_SYSEXT_IMAGES ?= ""

do_image[depends] += "${@' '.join('%s:do_image_complete' % n for n in (d.getVar('BOOTC_SYSEXT_IMAGES') or '').split())}"

# Run after do_rootfs has completely finished (package manager cleanup,
# manifests) and before any image type is generated: package-manager state
# must still be in /var during do_rootfs, but every artifact must see the
# bootc layout.
IMAGE_PREPROCESS_COMMAND += "bootc_prepare_rootfs; bootc_bake_sysext_images;"

bootc_prepare_rootfs() {
    # Exactly one kernel version must be installed
    kver=""
    for moddir in ${IMAGE_ROOTFS}/usr/lib/modules/*; do
        if [ -d "$moddir" ]; then
            if [ -n "$kver" ]; then
                bbfatal "bootc: multiple kernel versions in /usr/lib/modules, expected exactly one"
            fi
            kver=$(basename "$moddir")
        fi
    done
    if [ -z "$kver" ]; then
        bbfatal "bootc: no /usr/lib/modules/<version> in rootfs; add kernel-modules to the image"
    fi

    # Relocate the kernel image from /boot into the module directory
    kimg=""
    for k in ${IMAGE_ROOTFS}/boot/${KERNEL_IMAGETYPE}-*; do
        [ -f "$k" ] && kimg="$k"
    done
    if [ -z "$kimg" ]; then
        bbfatal "bootc: no ${KERNEL_IMAGETYPE}-* in /boot; add kernel-image to the image"
    fi
    install -m 0644 "$kimg" ${IMAGE_ROOTFS}/usr/lib/modules/$kver/vmlinuz

    # Bundle the initramfs alongside the kernel
    initrd=${DEPLOY_DIR_IMAGE}/${BOOTC_INITRAMFS_IMAGE}-${MACHINE}.cpio.gz
    if [ ! -e "$initrd" ]; then
        bbfatal "bootc: initramfs $initrd not found"
    fi
    install -m 0644 "$initrd" ${IMAGE_ROOTFS}/usr/lib/modules/$kver/initramfs.img

    # Device trees (kernel-devicetree installs them flat in /boot) move to
    # the ostree kernel layout; ostree deploys the directory into the
    # bootcsum dir and records an fdtdir BLS entry.
    for d in ${IMAGE_ROOTFS}/boot/*.dtb ${IMAGE_ROOTFS}/boot/*.dtbo; do
        [ -f "$d" ] || continue
        install -d ${IMAGE_ROOTFS}/usr/lib/modules/$kver/dtb
        mv "$d" ${IMAGE_ROOTFS}/usr/lib/modules/$kver/dtb/
    done

    # /boot is a mountpoint on the running system; its content lives in the
    # ostree repository and on the boot/ESP partitions.
    rm -rf ${IMAGE_ROOTFS}/boot
    install -d ${IMAGE_ROOTFS}/boot

    # Physical sysroot access points (see bootc baseimage/base)
    install -d ${IMAGE_ROOTFS}/sysroot
    if [ ! -e ${IMAGE_ROOTFS}/ostree ]; then
        ln -snf sysroot/ostree ${IMAGE_ROOTFS}/ostree
    fi

    # ostree prepare-root configuration; composefs is not enabled yet
    if [ ! -f ${IMAGE_ROOTFS}/usr/lib/ostree/prepare-root.conf ]; then
        install -d ${IMAGE_ROOTFS}/usr/lib/ostree
        cat > ${IMAGE_ROOTFS}/usr/lib/ostree/prepare-root.conf <<EOF
[composefs]
enabled = false
EOF
    fi

    # /var is machine-local state in the bootc model: seed the state
    # directories via the systemd-tmpfiles factory mechanism instead of
    # shipping content in the image. Symlinks (/var/run, /var/log, ...) and
    # /var/volatile are runtime plumbing shared by other rootfs postprocess
    # commands and stay in place.
    if [ -n "$(ls -A ${IMAGE_ROOTFS}/var 2>/dev/null)" ]; then
        install -d ${IMAGE_ROOTFS}/usr/share/factory/var
        install -d ${IMAGE_ROOTFS}/usr/lib/tmpfiles.d
        tmpfiles=${IMAGE_ROOTFS}/usr/lib/tmpfiles.d/bootc-var.conf
        echo "# Populate /var from factory defaults (generated by bootc-image.bbclass)" > $tmpfiles
        for e in ${IMAGE_ROOTFS}/var/* ${IMAGE_ROOTFS}/var/.[!.]*; do
            [ -e "$e" ] || [ -L "$e" ] || continue
            [ -L "$e" ] && continue
            name=$(basename "$e")
            [ "$name" = "volatile" ] && continue
            mv "$e" ${IMAGE_ROOTFS}/usr/share/factory/var/
            echo "C /var/$name - - - - -" >> $tmpfiles
        done
    fi
}

bootc_bake_sysext_images() {
    for name in ${BOOTC_SYSEXT_IMAGES}; do
        tarball=${DEPLOY_DIR_IMAGE}/$name-${MACHINE}.rootfs.tar
        if [ ! -e "$tarball" ]; then
            bbfatal "bootc: sysext tarball $tarball not found for BOOTC_SYSEXT_IMAGES entry '$name'"
        fi
        extdir=${IMAGE_ROOTFS}/etc/extensions/$name
        install -d "$extdir"
        tar -C "$extdir" -xf "$tarball"
    done
}

# Invoked via IMAGE_PREPROCESS_COMMAND by the bootc/dev-registry fragment
# only; marks BOOTC_DEV_REGISTRY as an insecure (HTTP) registry so
# 'bootc upgrade'/'switch' can pull from a plain-HTTP LAN dev registry.
bootc_write_dev_registries_conf () {
    install -d ${IMAGE_ROOTFS}${sysconfdir}/containers/registries.conf.d
    cat > ${IMAGE_ROOTFS}${sysconfdir}/containers/registries.conf.d/999-bootc-dev.conf <<EOF
[[registry]]
location = "${BOOTC_DEV_REGISTRY}"
insecure = true
EOF
}
