"""Run: python -m unittest discover -s tests -v"""
import sys
import unittest
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "reference"))
from failover_policy import FailoverPolicy


class TestFailoverPolicy(unittest.TestCase):
    def test_primary_stays_when_healthy(self):
        p = FailoverPolicy()
        for n in range(10):
            result = p.observe({'wireguard': True, 'openvpn': True}, n * 20)
            self.assertEqual(result['foreign_route'], 'wireguard')
            self.assertEqual(result['iran_route'], 'DIRECT_WAN')

    def test_secondary_after_three_failed_checks(self):
        p = FailoverPolicy()
        h = {'wireguard': False, 'openvpn': True}
        self.assertEqual(p.observe(h, 0)['foreign_route'], 'wireguard')
        self.assertEqual(p.observe(h, 10)['foreign_route'], 'wireguard')
        self.assertEqual(p.observe(h, 20)['foreign_route'], 'openvpn')
        self.assertEqual(p.observe(h, 30)['foreign_route'], 'openvpn')

    def test_all_down_blocked(self):
        p = FailoverPolicy()
        for t in (0, 10, 20):
            result = p.observe({}, t)
        self.assertEqual(result['foreign_route'], 'BLOCKED')
        self.assertTrue(result['fail_closed'])
        self.assertEqual(result['iran_route'], 'DIRECT_WAN')

    def test_return_requires_stable_primary(self):
        p = FailoverPolicy(return_stable_seconds=300)
        for t in (0, 10, 20):
            p.observe({'wireguard': False, 'openvpn': True}, t)
        self.assertEqual(p.active, 'openvpn')
        self.assertEqual(p.observe({'wireguard': True, 'openvpn': True}, 30)['active_profile'], 'openvpn')
        self.assertEqual(p.observe({'wireguard': True, 'openvpn': True}, 329)['active_profile'], 'openvpn')
        self.assertEqual(p.observe({'wireguard': True, 'openvpn': True}, 330)['active_profile'], 'wireguard')

    def test_restore_after_all_down(self):
        p = FailoverPolicy(consecutive_failures=1)
        p.observe({}, 0)
        self.assertIsNone(p.active)
        result = p.observe({'vless': True}, 5)
        self.assertEqual(result['active_profile'], 'vless')


if __name__ == '__main__':
    unittest.main()
