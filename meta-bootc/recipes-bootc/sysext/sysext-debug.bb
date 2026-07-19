SUMMARY = "systemd-sysext extension: process and binary debugging tools"
DESCRIPTION = "On-target debugging bundle for embedded development: syscall and \
library-call tracing (strace, ltrace), native and remote debugging (gdb, \
gdbserver), and the binutils/elfutils toolbox (objdump, readelf, nm, \
addr2line, eu-*) for picking apart binaries on the hardware itself. Pure \
/usr content with no kernel coupling, so the built extension is reusable \
across images sharing the same distro ID/VERSION_ID."

LICENSE = "MIT"

inherit bootc-sysext-image

IMAGE_INSTALL = "\
    strace \
    ltrace \
    gdb \
    gdbserver \
    file \
    binutils \
    elfutils \
    elfutils-binutils \
"
