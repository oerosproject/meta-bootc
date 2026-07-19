# Shape an image recipe's rootfs into a systemd-sysext extension image:
# a plain directory (no squashfs/erofs/dm-verity yet -- mirrors this
# project's "start simple, harden later" pattern, same as composefs being
# deferred) carrying only /usr and /opt content plus the extension-release
# file systemd-sysext(8) requires for compatibility matching against the
# host's /etc/os-release.
#
# Consumed by bootc-image.bbclass via BOOTC_SYSEXT_IMAGES, which bakes the
# built extension into the base image's /etc/extensions/<name>/ -- see
# that class for why /etc (not /var/lib/extensions) is required for the
# content to actually update on 'bootc upgrade'.

inherit image

# Recipes using this class are content-only: no kernel, no init manager,
# no boot packagegroup. Keep the rootfs to exactly IMAGE_INSTALL.
ROOTFS_BOOTSTRAP_INSTALL = ""

# Deployed as a plain tarball; bootc-image.bbclass unpacks this into the
# consuming image's /etc/extensions/<name>/.
IMAGE_FSTYPES = "tar"

# Name of the extension: the mount name systemd-sysext uses, the
# extension-release.<name> filename, and the /etc/extensions/<name>
# directory the consuming image stages it into.
BOOTC_SYSEXT_NAME ?= "${PN}"

IMAGE_PREPROCESS_COMMAND:append = " bootc_sysext_prepare_rootfs;"

bootc_sysext_prepare_rootfs() {
    # systemd-sysext only ever merges /usr and /opt into the host; content
    # anywhere else in the image is silently ignored at runtime.
    #
    # /etc routinely picks up machine- and package-postprocess-generated
    # boilerplate no matter what's in IMAGE_INSTALL (image.bbclass's own
    # version/timestamp/machine-id stamps, ldconfig's cache/conf for any
    # ELF binary, meta-raspberrypi's rpi_generate_sysctl_config on RPi
    # machines, and so on) -- an exhaustive allowlist of these would grow
    # forever as more machines/packages are added, and none of it is a
    # real authoring mistake, so it's a warning, not a build failure.
    # Usrmerge compatibility symlinks (bin/sbin/lib -> usr/...) are
    # likewise always present and harmless -- their *targets* are the
    # real, merged content. Anything else outside /usr,/opt,/etc *is*
    # worth failing the build on: there's no known legitimate reason for
    # it, and unlike /etc it won't be systemd-sysext's job to ignore.
    for d in ${IMAGE_ROOTFS}/*; do
        [ -e "$d" ] || continue
        name=$(basename "$d")
        case "$name" in
        usr|opt) continue ;;
        esac
        if [ -L "$d" ]; then
            target=$(readlink "$d")
            case "$target" in
            usr/*|/usr/*) continue ;;
            esac
            bbfatal "bootc-sysext: symlink '$name' -> '$target' is outside /usr,/opt and will not be merged by systemd-sysext"
        fi
        [ -d "$d" ] || continue
        extra=$(cd ${IMAGE_ROOTFS} && find "$name" -type f)
        [ -n "$extra" ] || continue
        if [ "$name" = "etc" ]; then
            bbwarn "bootc-sysext: /etc content outside /usr,/opt will not be merged by systemd-sysext (expected boilerplate): $extra"
        else
            bbfatal "bootc-sysext: '$name' is outside /usr,/opt,/etc and will not be merged by systemd-sysext: $extra"
        fi
    done

    # ID/VERSION_ID generated from the same globals os-release.bb uses
    # (${DISTRO}/${DISTRO_VERSION}), sanitised the same way it does, so
    # this always agrees with whatever the consuming image's own
    # /etc/os-release will contain -- no cross-recipe parsing needed.
    sysext_id=$(echo -n '${DISTRO}' | tr '+ ' '-_' | tr '[:upper:]' '[:lower:]')
    sysext_version_id=$(echo -n '${DISTRO_VERSION}' | tr '+ ' '-_' | tr '[:upper:]' '[:lower:]')

    install -d ${IMAGE_ROOTFS}/usr/lib/extension-release.d
    cat > ${IMAGE_ROOTFS}/usr/lib/extension-release.d/extension-release.${BOOTC_SYSEXT_NAME} <<EOF
ID=$sysext_id
VERSION_ID=$sysext_version_id
EOF
}
