SUMMARY = "systemd-sysext extension: on-target Python scripting"
DESCRIPTION = "Full python3 with the standard module set for quick \
hardware-poking scripts, ad-hoc HTTP servers for shuttling files, and \
on-target test harnesses. Tens of megabytes -- which is exactly why it \
is an extension rather than base-image content."

LICENSE = "MIT"

inherit bootc-sysext-image

IMAGE_INSTALL = "\
    python3 \
    python3-modules \
"
