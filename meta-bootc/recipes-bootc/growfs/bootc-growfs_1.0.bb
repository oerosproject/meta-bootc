SUMMARY = "Grow the root partition and filesystem to fill the disk on boot"
DESCRIPTION = "One-shot systemd service that grows the partition backing the \
ostree sysroot (and its ext4 filesystem) to fill the physical disk, online, \
preserving the hybrid MBR that Raspberry Pi machines boot through. Idempotent: \
a no-op once grown or when there is nothing meaningful to gain. Packaged \
instead of systemd-repart because libfdisk-based GPT writers regenerate the \
protective MBR, which would clobber the hybrid MBR the RPi boot ROM needs."
LICENSE = "MIT"
LIC_FILES_CHKSUM = "file://${COREBASE}/meta/COPYING.MIT;md5=3da9cfbcb788c80a0384361b4de20420"

SRC_URI = " \
    file://bootc-growfs.sh \
    file://bootc-growfs.service \
"

S = "${UNPACKDIR}"

inherit systemd

SYSTEMD_SERVICE:${PN} = "bootc-growfs.service"

do_install() {
    install -d ${D}${libexecdir}
    install -m 0755 ${S}/bootc-growfs.sh ${D}${libexecdir}/bootc-growfs
    install -d ${D}${systemd_system_unitdir}
    install -m 0644 ${S}/bootc-growfs.service ${D}${systemd_system_unitdir}/bootc-growfs.service
}

FILES:${PN} += "${libexecdir}/bootc-growfs ${systemd_system_unitdir}/bootc-growfs.service"

RDEPENDS:${PN} = "util-linux-sfdisk util-linux-partx e2fsprogs-resize2fs"
