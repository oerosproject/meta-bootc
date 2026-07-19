# bootc/ostree systems regenerate the grub configuration on the target when
# staging a new deployment ('bootc upgrade'/'bootc switch'). The target does
# not carry grub2-mkconfig, so use ostree's builtin generator
# (ostree-grub-generator) just like the -native build does.
#
# libarchive: bootc/ostree-ext imports each pulled container layer as a tar
# stream; without it, 'bootc upgrade'/'switch' fails at the first real
# network pull with "not compiled with libarchive support" (not caught by
# build-time testing, which never exercises a registry pull on-target).
PACKAGECONFIG:append:class-target = " builtin-grub2-mkconfig libarchive"
