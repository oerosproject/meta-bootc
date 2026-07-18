#
# OEQA runtime tests for bootc images
#
# SPDX-License-Identifier: MIT
#

import json

from oeqa.runtime.case import OERuntimeTestCase
from oeqa.core.decorator.depends import OETestDepends
from oeqa.runtime.decorator.package import OEHasPackage


class BootcTest(OERuntimeTestCase):

    @OETestDepends(['ssh.SSHTest.test_ssh'])
    def test_systemd_running(self):
        status, output = self.target.run(
            'systemctl is-system-running --wait || true')
        self.assertIn(output.strip(), ['running', 'degraded'],
                      msg='system state is %s' % output)
        if output.strip() == 'degraded':
            _, failed = self.target.run('systemctl --failed --no-legend')
            self.logger.warning('degraded system, failed units: %s' % failed)

    @OETestDepends(['ssh.SSHTest.test_ssh'])
    @OEHasPackage(['ostree'])
    def test_ostree_deployment(self):
        status, output = self.target.run('ostree admin status')
        self.assertEqual(status, 0, msg='ostree admin status failed: %s' % output)
        self.assertIn('yocto', output,
                      msg='expected stateroot not found: %s' % output)
        # The booted deployment is marked with '*'
        self.assertIn('*', output, msg='no booted deployment: %s' % output)

        # The root must actually be an ostree deployment, not the physical root
        status, output = self.target.run('test -L /ostree && mountpoint -q /sysroot')
        self.assertEqual(status, 0, msg='not running from an ostree deployment')

    @OETestDepends(['bootc.BootcTest.test_ostree_deployment'])
    @OEHasPackage(['bootc'])
    def test_bootc_status(self):
        status, output = self.target.run('bootc status --format json')
        self.assertEqual(status, 0, msg='bootc status failed: %s' % output)
        st = json.loads(output)
        booted = st.get('status', {}).get('booted')
        self.assertTrue(booted, msg='no booted deployment in bootc status: %s' % output)
        image = booted.get('image')
        self.assertTrue(image, msg='booted deployment has no image reference: %s' % output)

    @OETestDepends(['ssh.SSHTest.test_ssh'])
    @OEHasPackage(['podman'])
    def test_podman_smoke(self):
        status, output = self.target.run('podman info')
        self.assertEqual(status, 0, msg='podman info failed: %s' % output)
        status, output = self.target.run('podman ps')
        self.assertEqual(status, 0, msg='podman ps failed: %s' % output)
