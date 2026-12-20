"""Exercise fleet-ssh without contacting a server or using a hardware key."""
import importlib.util
from pathlib import Path
import subprocess
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location(
    "fleet", Path(__file__).resolve().parents[1] / "home/modules/fleet-ssh.py"
)
fleet = importlib.util.module_from_spec(spec)
spec.loader.exec_module(fleet)


class FleetSession(unittest.TestCase):
    def test_deadline_counts_suspend_and_active_channels(self):
        with patch.object(fleet.sp, "Popen") as start, patch.object(
            fleet.time, "clock_gettime", side_effect=[100, 101, 86501]
        ):
            child = start.return_value.__enter__.return_value
            child.poll.return_value = None
            child.wait.side_effect = [subprocess.TimeoutExpired("ssh", 1), 0]
            self.assertEqual(fleet.run_master("worker", "/tmp/example"), 0)
            child.terminate.assert_called_once()
            self.assertIn("ForwardAgent=no", start.call_args.args[0])
            self.assertIn("ControlPersist=no", start.call_args.args[0])

    def test_loss_does_not_reauthenticate(self):
        with patch.object(fleet.sp, "Popen") as start:
            child = start.return_value.__enter__.return_value
            child.poll.return_value = 255
            child.returncode = 255
            self.assertEqual(fleet.run_master("worker", "/tmp/example"), 255)
            start.assert_called_once()

    def test_close_only_stops_matching_unit(self):
        with patch.object(fleet.sys, "argv", ["fleet-ssh", "close", "worker"]), patch.object(
            Path, "read_text", return_value="# fleet-session worker"
        ), patch.object(
            fleet.sp, "check_output",
            return_value=f"controlpath /run/user/{fleet.os.getuid()}/orb-fleet-abc",
        ), patch.object(fleet.sp, "call", return_value=0) as call:
            self.assertEqual(fleet.main(), 0)
            call.assert_called_once_with(["systemctl", "--user", "stop", "orb-fleet-abc.service"])


if __name__ == "__main__":
    unittest.main()
