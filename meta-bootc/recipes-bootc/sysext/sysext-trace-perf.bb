SUMMARY = "systemd-sysext extension: performance analysis and tracing tools"
DESCRIPTION = "Performance and system-analysis bundle: perf, ftrace capture \
(trace-cmd), iostat/mpstat/pidstat (sysstat), interactive process view \
(htop), power analysis (powertop) and load generation (stress-ng). \
KERNEL-LOCKED: perf is built from the kernel recipe and must match the \
running kernel, so unlike the other bundles this extension is NOT \
reusable across images with different kernels. Safe in this project \
because extensions are baked into the OS image and update atomically \
with the kernel via 'bootc upgrade' (SPEC (S)10 catalogue notes)."

LICENSE = "MIT"

inherit bootc-sysext-image

IMAGE_INSTALL = "\
    perf \
    trace-cmd \
    sysstat \
    htop \
    powertop \
    stress-ng \
"
