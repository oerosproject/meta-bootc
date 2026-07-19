SUMMARY = "systemd-sysext extension: interactive-shell quality of life"
DESCRIPTION = "Comfort tools for working on the target over serial or ssh: \
vim, tmux (a multiplexer transforms what a single serial console can do), \
less and rsync. Deliberately excludes tree, which bootc-sysext-example \
provides -- its presence must keep unambiguously proving that *that* \
extension merged."

LICENSE = "MIT"

inherit bootc-sysext-image

IMAGE_INSTALL = "\
    vim \
    tmux \
    less \
    rsync \
"
