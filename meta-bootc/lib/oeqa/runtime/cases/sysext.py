#
# OEQA runtime tests for the systemd-sysext extensions
#
# SPDX-License-Identifier: MIT
#

from oeqa.runtime.case import OERuntimeTestCase
from oeqa.core.decorator.depends import OETestDepends


class SysextTest(OERuntimeTestCase):

    # Every extension bootc-image-base bakes in (BOOTC_SYSEXT_IMAGES),
    # paired with a marquee tool whose successful run proves that
    # extension's content actually merged and executes -- not merely
    # that a directory exists under /etc/extensions.
    EXTENSIONS = {
        'bootc-sysext-example': 'tree --version',
        'sysext-debug': 'strace -V',
        'sysext-hw-bringup': 'gpiodetect --version',
        'sysext-shell-comfort': 'tmux -V',
        'sysext-net-debug': 'tcpdump --version',
        'sysext-storage': 'fio --version',
        'sysext-trace-perf': 'perf --version',
        'sysext-python': 'python3 --version',
    }

    @OETestDepends(['ssh.SSHTest.test_ssh'])
    def test_sysext_merged(self):
        status, output = self.target.run('systemd-sysext status')
        self.assertEqual(status, 0, msg='systemd-sysext status failed: %s' % output)
        for name in self.EXTENSIONS:
            self.assertIn(name, output,
                          msg='%s not listed as merged: %s' % (name, output))

    @OETestDepends(['sysext.SysextTest.test_sysext_merged'])
    def test_sysext_content_present(self):
        for name, probe in self.EXTENSIONS.items():
            status, output = self.target.run(probe)
            self.assertEqual(status, 0,
                             msg='%r (from %s) failed: %s' % (probe, name, output))
