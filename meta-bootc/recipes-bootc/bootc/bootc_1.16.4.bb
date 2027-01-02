SUMMARY = "Boot and upgrade via container images"
DESCRIPTION = "Transactional, in-place operating system updates using OCI/Docker \
container images. bootc is the key component in a broader mission of bootable \
containers."
HOMEPAGE = "https://github.com/bootc-dev/bootc"
LICENSE = "${@'Apache-2.0 | MIT' if 'wrynose' in d.getVar('LAYERSERIES_CORENAMES').split() else 'Apache-2.0 OR MIT'}"
LIC_FILES_CHKSUM = "file://LICENSE-APACHE;md5=fa818a259cbed7ce8bc2a22d35a464fc \
                    file://LICENSE-MIT;md5=b377b220f43d747efdec40d69fcaa69d"

inherit cargo cargo-update-recipe-crates pkgconfig

SRC_URI = "git://github.com/bootc-dev/bootc;protocol=https;nobranch=1;tag=v${PV};rev=20d17fcd736177023dd44e73c3e82fbf1cae8a0f"

# Crates that the workspace pulls from git rather than crates.io. They are
# fetched here and wired into cargo via the [patch] sections written by
# bootc_patch_git_crates below.
COMPOSEFS_RS_REV = "a29622c53e4027901620dfe761b14b0310ce7edb"
BCVK_REV = "bdf106c74c13a0a1a4b39f9ad0f52b238fe2d318"
SRC_URI += "\
    git://github.com/composefs/composefs-rs;protocol=https;nobranch=1;name=composefs;rev=${COMPOSEFS_RS_REV};destsuffix=cargo-git/composefs-rs \
    git://github.com/bootc-dev/bcvk;protocol=https;nobranch=1;name=bcvk;rev=${BCVK_REV};destsuffix=cargo-git/bcvk \
"
SRCREV_FORMAT = "composefs_bcvk"

require ${BPN}-crates.inc

# Crates provided by the git checkouts above, as subdirectories of each
# repository's crates/ directory.
COMPOSEFS_RS_CRATES = "composefs composefs-boot composefs-ctl composefs-fuse \
                       composefs-ioctls composefs-oci composefs-splitdirfdstream \
                       composefs-storage"
BCVK_CRATES = "bcvk-qemu"

# oe-core's cargo_common_do_patch_paths only supports crates living at the root
# of their git repository; both repositories here are cargo workspaces, so the
# [patch] entries must point at the individual crate subdirectories. Replace
# the class postfunc with our own implementation.
python __anonymous() {
    postfuncs = d.getVarFlag("do_configure", "postfuncs") or ""
    postfuncs = postfuncs.replace("cargo_common_do_patch_paths", "")
    d.setVarFlag("do_configure", "postfuncs", postfuncs)
}

python bootc_patch_git_crates() {
    import shutil

    cargo_config = os.path.join(d.getVar("CARGO_HOME"), "config.toml")
    unpackdir = d.getVar("UNPACKDIR")

    repos = {
        "https://github.com/composefs/composefs-rs":
            ("composefs-rs", d.getVar("COMPOSEFS_RS_CRATES").split()),
        "https://github.com/bootc-dev/bcvk":
            ("bcvk", d.getVar("BCVK_CRATES").split()),
    }

    with open(cargo_config, "a+") as config:
        for repo, (subdir, crates) in repos.items():
            print('\n[patch."%s"]' % repo, file=config)
            for crate in crates:
                path = os.path.join(unpackdir, "cargo-git", subdir, "crates", crate)
                print('%s = { path = "%s" }' % (crate, path), file=config)

    # As in cargo_common_do_patch_paths: with --frozen, cargo refuses to
    # rewrite Cargo.lock for the patched sources, so drop the git source
    # lines from the lockfile ourselves.
    lockfile = d.getVar("CARGO_LOCK_PATH")
    lockfile_orig = lockfile + ".orig"
    if not os.path.exists(lockfile_orig):
        shutil.copy(lockfile, lockfile_orig)
    with open(lockfile_orig, "r") as f:
        newlines = [line for line in f.readlines()
                    if not line.startswith('source = "git')]
    with open(lockfile, "w") as f:
        f.writelines(newlines)
}
do_configure[postfuncs] += "bootc_patch_git_crates"

DEPENDS = "ostree openssl zlib glib-2.0"

# bootc drives image pulls through skopeo (containers-image-proxy) and manages
# deployments through libostree/the ostree CLI.
RDEPENDS:${PN} = "ostree skopeo util-linux"
RRECOMMENDS:${PN} = "podman"

# Build only the binaries we ship; the workspace also carries xtask (manpage
# generator, needs 'cargo run') and integration test harnesses.
CARGO_BUILD_FLAGS:append = " --package bootc --package system-reinstall-bootc"

do_install () {
    install -D -m 0755 ${B}/target/${CARGO_TARGET_SUBDIR}/bootc ${D}${bindir}/bootc
    install -D -m 0755 ${B}/target/${CARGO_TARGET_SUBDIR}/system-reinstall-bootc ${D}${bindir}/system-reinstall-bootc

    install -d -m 0755 ${D}${nonarch_libdir}/bootc/bound-images.d
    install -d -m 0755 ${D}${nonarch_libdir}/bootc/kargs.d
    install -d -m 0755 ${D}${nonarch_libdir}/bootc/install
    ln -s ../../../sysroot/ostree/bootc/storage ${D}${nonarch_libdir}/bootc/storage

    install -D -m 0755 ${S}/crates/cli/bootc-generator-stub \
        ${D}${systemd_unitdir}/system-generators/bootc-systemd-generator
    # The stub is a one-line exec; don't pull bash into the image for it
    sed -i '1s|^#!/bin/bash|#!/bin/sh|' \
        ${D}${systemd_unitdir}/system-generators/bootc-systemd-generator

    install -d ${D}${systemd_system_unitdir}
    for unit in bootc-fetch-apply-updates.service bootc-fetch-apply-updates.timer \
                bootc-finalize-staged.service bootc-sysusers-shadow-sync.service \
                bootc-status-updated.path bootc-status-updated.target \
                bootc-status-updated-onboot.target; do
        install -m 0644 ${S}/systemd/$unit ${D}${systemd_system_unitdir}
    done

    # Reference base image layout (ostree prepare-root configuration and
    # sysroot skeleton), as installed by the upstream Makefile. The image
    # classes consume this when assembling bootc images.
    install -D -m 0644 ${S}/baseimage/base/usr/lib/ostree/prepare-root.conf \
        ${D}${datadir}/doc/bootc/baseimage/base/usr/lib/ostree/prepare-root.conf
}

FILES:${PN} += "${nonarch_libdir}/bootc ${systemd_unitdir}"
FILES:${PN}-doc += "${datadir}/doc/bootc"
