SUMMARY = "systemd-sysext extension: hardware bring-up and bus-poking tools"
DESCRIPTION = "Bus- and pin-level tools for board bring-up and hardware \
debugging: I2C (i2cdetect/i2cget/i2cset), GPIO character-device tools \
(gpiodetect/gpioget/gpioset/gpiomon), raw register access (devmem2), \
SocketCAN utilities (candump/cansend), input-event testing (evtest), \
device enumeration (lsusb/lspci), the device tree compiler (dtc -- \
decompile the running tree with 'dtc -I fs /proc/device-tree'), and MTD \
utilities. No SPI tools: no spi-tools recipe exists in the pinned layers."

LICENSE = "MIT"

inherit bootc-sysext-image

IMAGE_INSTALL = "\
    i2c-tools \
    libgpiod-tools \
    devmem2 \
    can-utils \
    evtest \
    usbutils \
    pciutils \
    dtc \
    mtd-utils \
"
