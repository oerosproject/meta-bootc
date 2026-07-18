# Produce a bootable UEFI disk image whose root filesystem is an ostree
# deployment of the image rootfs, recognizable and upgradable by bootc.
#
# This performs, at build time with ostree-native, the equivalent of what
# 'bootc install to-filesystem' does on target:
#
#   1. commit the prepared rootfs (etc moved to usr/etc) into an ostree repo
#   2. create a physical sysroot (ostree admin init-fs / stateroot-init)
#   3. pull the commit and 'ostree admin deploy' it; ostree-native runs its
#      bundled ostree-grub-generator to emit boot/grub2/grub.cfg from the
#      boot loader entries
#   4. replace the deployment origin with the bootc container-image-reference
#
# The wic layout (bootc-efi.wks.in) assembles two partitions: an ESP with
# grub-efi and a stub config that chains to the ostree-generated
# /boot/grub2/grub.cfg on the root partition, and the root partition
# carrying the physical sysroot.

inherit bootc-image

require conf/image-uefi.conf

# plain assignment: machine configs commonly set a WKS_FILE default that
# would otherwise win over the bootc layout
WKS_FILE = "bootc-efi.wks.in"
IMAGE_FSTYPES += "wic wic.qcow2"

# Filesystem label of the root partition, referred to by the root= karg
BOOTC_ROOT_LABEL ?= "otaroot"

# Additional kernel arguments baked into the boot loader entries.
# The last console= owns /dev/console (userspace output); keep serial last.
BOOTC_KERNEL_ARGS ?= "rw rootwait console=tty0 console=ttyS0,115200"

# GRUB root for the partition holding /boot; the ESP is gpt1 and the
# root partition gpt2 in bootc-efi.wks.in
BOOTC_GRUB_BOOT_ROOT ?= "(hd0,gpt2)"

BOOTC_WORKDIR = "${WORKDIR}/bootc"
BOOTC_SYSROOT_DIR = "${BOOTC_WORKDIR}/sysroot"
BOOTC_ESP_DIR = "${BOOTC_WORKDIR}/esp"
BOOTC_OSTREE_TREE = "${BOOTC_WORKDIR}/ostree-tree"
BOOTC_OSTREE_REPO = "${BOOTC_WORKDIR}/ostree-repo"

# pseudo only emulates root within an allowlist of paths; our staging
# trees need ownership/xattr faking too
PSEUDO_INCLUDE_PATHS .= ",${BOOTC_WORKDIR}"

EXTRA_IMAGEDEPENDS:append:qemuall = " ovmf"

# Boot the assembled UEFI disk in QEMU rather than direct kernel boot
QB_DEFAULT_FSTYPE:qemuall = "wic"
QB_DEFAULT_KERNEL:qemuall = "none"

fakeroot do_bootc_sysroot() {
    # 1. Committable tree: copy of the rootfs with /etc -> /usr/etc
    #    (the inverse of the three-way /etc merge ostree performs on deploy).
    #    A tar pipe preserves ownership/xattrs reliably under pseudo where
    #    cp -a does not.
    mkdir -p ${BOOTC_OSTREE_TREE}
    tar -C ${IMAGE_ROOTFS} -cf - . | tar -C ${BOOTC_OSTREE_TREE} -xpf -
    if [ -d ${BOOTC_OSTREE_TREE}/etc ]; then
        mv ${BOOTC_OSTREE_TREE}/etc ${BOOTC_OSTREE_TREE}/usr/etc
    fi

    ostree --repo=${BOOTC_OSTREE_REPO} init --mode=bare-user
    ostree --repo=${BOOTC_OSTREE_REPO} commit \
        --branch=${BOOTC_OSTREE_REF} \
        --tree=dir=${BOOTC_OSTREE_TREE} \
        --bootable \
        --subject "${IMAGE_BASENAME} build ${DATETIME}"

    # 2. Physical sysroot
    ostree admin init-fs --modern ${BOOTC_SYSROOT_DIR}
    ostree admin stateroot-init --sysroot=${BOOTC_SYSROOT_DIR} ${BOOTC_OSNAME}

    # Have the deploy step generate grub configuration from the boot loader
    # entries. /boot lives on the root partition, so kernel paths in the
    # generated config need the /boot prefix (see ostree-grub-generator).
    # The generated file lands in boot/loader.<N>/grub.cfg; boot/loader is
    # an atomically-swapped symlink to the current version.
    ostree config --repo=${BOOTC_SYSROOT_DIR}/ostree/repo set sysroot.bootloader grub2

    # 3. Deploy (--karg-append: plain --karg replaces same-key args, which
    #    would collapse multiple console= settings into one)
    ostree --repo=${BOOTC_SYSROOT_DIR}/ostree/repo pull-local ${BOOTC_OSTREE_REPO} ${BOOTC_OSTREE_REF}
    kargs=""
    for karg in root=LABEL=${BOOTC_ROOT_LABEL} ${BOOTC_KERNEL_ARGS}; do
        kargs="$kargs --karg-append=$karg"
    done
    OSTREE_BOOT_PARTITION="/boot" ostree admin deploy \
        --sysroot=${BOOTC_SYSROOT_DIR} --os=${BOOTC_OSNAME} \
        $kargs ${BOOTC_OSTREE_REF}

    # 4. bootc origin: replace the refspec origin written by ostree with the
    #    container image reference (see origin_from_imageref in bootc)
    for origin in ${BOOTC_SYSROOT_DIR}/ostree/deploy/${BOOTC_OSNAME}/deploy/*.origin; do
        cat > "$origin" <<EOF
[origin]
container-image-reference=${BOOTC_IMAGE_REFERENCE}
EOF
    done

    # 5. Conventional static redirect (what an installer would create once);
    #    ostree only ever rewrites boot/loader.<N>/grub.cfg
    mkdir -p ${BOOTC_SYSROOT_DIR}/boot/grub2
    cat > ${BOOTC_SYSROOT_DIR}/boot/grub2/grub.cfg <<EOF
configfile /boot/loader/grub.cfg
EOF

    # 6. ESP: grub-efi plus a stub config chaining to the generated one
    mkdir -p ${BOOTC_ESP_DIR}${EFIDIR}
    install -m 0644 ${DEPLOY_DIR_IMAGE}/grub-efi-${EFI_BOOT_IMAGE} \
        ${BOOTC_ESP_DIR}${EFIDIR}/${EFI_BOOT_IMAGE}
    cat > ${BOOTC_ESP_DIR}${EFIDIR}/grub.cfg <<EOF
set timeout=1
set root=${BOOTC_GRUB_BOOT_ROOT}
configfile /boot/loader/grub.cfg
EOF
}
do_bootc_sysroot[depends] += "ostree-native:do_populate_sysroot grub-efi:do_deploy virtual/fakeroot-native:do_populate_sysroot"
do_bootc_sysroot[vardepsexclude] += "DATETIME"
do_bootc_sysroot[cleandirs] = "${BOOTC_SYSROOT_DIR} ${BOOTC_ESP_DIR} ${BOOTC_OSTREE_TREE} ${BOOTC_OSTREE_REPO}"
# after do_image so the rootfs has been through bootc_prepare_rootfs
addtask bootc_sysroot after do_image before do_image_wic
