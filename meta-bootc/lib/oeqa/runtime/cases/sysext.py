#
# OEQA runtime tests for the systemd-sysext example extension
#
# SPDX-License-Identifier: MIT
#

from oeqa.runtime.case import OERuntimeTestCase
from oeqa.core.decorator.depends import OETestDepends


class SysextTest(OERuntimeTestCase):

    @OETestDepends(['ssh.SSHTest.test_ssh'])
    def test_sysext_merged(self):
        status, output = self.target.run('systemd-sysext status')
        self.assertEqual(status, 0, msg='systemd-sysext status failed: %s' % output)
        self.assertIn('bootc-sysext-example', output,
                      msg='bootc-sysext-example not listed as merged: %s' % output)

    @OETestDepends(['sysext.SysextTest.test_sysext_merged'])
    def test_sysext_content_present(self):
        status, output = self.target.run('test -x /usr/bin/tree')
        self.assertEqual(status, 0,
                          msg='tree (from the example sysext) not found under /usr: %s' % output)
