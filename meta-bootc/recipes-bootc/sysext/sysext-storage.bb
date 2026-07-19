SUMMARY = "systemd-sysext extension: storage health and benchmarking tools"
DESCRIPTION = "Storage diagnostics for embedded media: eMMC/SD register \
interrogation (mmc-utils), NVMe administration (nvme-cli), SMART health \
(smartmontools), real I/O benchmarking (fio), ATA tuning (hdparm) and \
RAM testing (memtester). fio would have quantified this project's \
5 MB/s SD-card write ceiling in one command."

LICENSE = "MIT"

inherit bootc-sysext-image

IMAGE_INSTALL = "\
    mmc-utils \
    nvme-cli \
    smartmontools \
    fio \
    hdparm \
    memtester \
"
