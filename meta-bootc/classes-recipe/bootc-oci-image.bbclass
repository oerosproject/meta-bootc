# Produce a bootc-compatible OCI container image from the image rootfs.
#
# Builds on meta-virtualization's image-oci class; the bootc-specific parts
# are the rootfs preparation (bootc-image.bbclass) and the OCI config:
# bootable-container labels and an init entrypoint.
#
# The result in ${DEPLOYDIR} is a standard OCI layout (and tarball) that can
# be pushed with skopeo, e.g.:
#   skopeo copy oci-archive:<image>.rootfs-oci-latest-x86_64-linux.oci-image.tar \
#       docker://registry.example.com/myimage:latest
#
# 'bootc switch'/'bootc upgrade' on a running system can then pull it.

inherit bootc-image image-oci

IMAGE_FSTYPES += "container oci"

# Unlike application containers, a bootable container image carries the
# kernel; don't warn about not using linux-dummy
IMAGE_CONTAINER_NO_DUMMY = "1"

# A bootable container runs its init when started as a regular container
# (plain assignment: image-oci's ?= "" default has already been applied)
OCI_IMAGE_ENTRYPOINT = "/sbin/init"

# Labels that mark the image as a bootable container
OCI_IMAGE_LABELS:append = " containers.bootc=1 ostree.bootable=true"

# Emit the oci-archive tarball next to the oci directory layout
OCI_IMAGE_TAR_OUTPUT ?= "true"
