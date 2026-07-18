SUMMARY = "initramfs-framework module for booting ostree deployments"
DESCRIPTION = "Prepares the ostree deployment selected by the ostree= kernel \
argument between the rootfs and finish modules (the classic \
ostree-prepare-root sequence, implemented in shell), so that the system \
switch_roots into the deployment instead of the physical root."
LICENSE = "MIT"
LIC_FILES_CHKSUM = "file://${COREBASE}/meta/COPYING.MIT;md5=3da9cfbcb788c80a0384361b4de20420"

SRC_URI = "file://ostree"

S = "${UNPACKDIR}"

do_install() {
    install -d ${D}/init.d
    install -m 0755 ${S}/ostree ${D}/init.d/95-ostree
}

FILES:${PN} = "/init.d/95-ostree"

RDEPENDS:${PN} = "initramfs-framework-base"
