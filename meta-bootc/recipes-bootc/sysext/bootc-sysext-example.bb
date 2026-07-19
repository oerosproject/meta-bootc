SUMMARY = "Reference systemd-sysext extension image: adds 'tree'"
DESCRIPTION = "Minimal example demonstrating bootc-sysext-image.bbclass: merges the 'tree' \
CLI utility into /usr via systemd-sysext, purely to prove the mechanism end to end. 'tree' is \
never installed by bootc-image-base itself, so its presence after boot unambiguously confirms \
the extension was merged rather than already present."

LICENSE = "MIT"

inherit bootc-sysext-image

# BOOTC_SYSEXT_NAME left at its default (${PN}): the consuming image
# stages this extension into /etc/extensions/<recipe-name>/ (see
# bootc-image.bbclass), and systemd-sysext requires that directory name
# to match the extension-release.<name> suffix exactly -- letting both
# default to the recipe name keeps them in sync with no extra plumbing.
IMAGE_INSTALL = "tree"
