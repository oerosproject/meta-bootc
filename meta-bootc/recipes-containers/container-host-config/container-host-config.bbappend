# The stock storage.conf selects the vfs graph driver for build-time
# reasons (deploying pre-built containers into a rootfs under
# pseudo/fakeroot) that don't apply to a bootc target at runtime -- and
# on-target vfs is pathological: with no layering, every image layer is
# a full copy of the merged tree below it, so pulling a multi-layer
# application image writes many times its real size and can fill the
# disk (found on RPi5 hardware with an 11-layer ~1 GB image; the OEQA
# podman smoke test can't catch it, its single-layer image is too
# small to hurt). The kernel side is already guaranteed: systemd-sysext
# depends on overlayfs. Native/nativesdk variants keep vfs for the
# build-time case the default was chosen for.
do_install:append:class-target() {
    sed -i 's|^driver = "vfs"$|driver = "overlay"|' \
        ${D}${sysconfdir}/containers/storage.conf
}
