# bootc/ostree systems regenerate the grub configuration on the target when
# staging a new deployment ('bootc upgrade'/'bootc switch'). The target does
# not carry grub2-mkconfig, so use ostree's builtin generator
# (ostree-grub-generator) just like the -native build does.
PACKAGECONFIG:append:class-target = " builtin-grub2-mkconfig"
