import contextlib
import io
import json
import sys
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
import post_reboot_check as check

SECRET = "sk-secret-test-only"


def active(start=100):
    return {"LoadState": "loaded", "ActiveState": "active", "UnitFileState": "enabled",
            "ExecMainStartTimestampMonotonic": str(start * 1000000)}


def journal(*entries):
    return "\n".join(json.dumps({"MESSAGE": message, "__MONOTONIC_TIMESTAMP": str(t * 1000000)})
                     for t, message in entries)


class DiagnosisTests(unittest.TestCase):
    def test_unit_states(self):
        info = active()
        self.assertEqual(check.unit_status(info, 120, 180)[0], "PASS")
        self.assertEqual(check.unit_status(None, 120, 180)[0], "UNKNOWN")
        info["ActiveState"] = "activating"
        self.assertEqual(check.unit_status(info, 120, 180)[0], "WAIT")
        self.assertEqual(check.unit_status(info, 281, 180)[0], "FAIL")
        info.update(SubState="auto-restart", NRestarts="3")
        self.assertEqual(check.unit_status(info, 120, 180)[0], "FAIL")
        info["ActiveState"] = "failed"
        self.assertEqual(check.unit_status(info, 120, 180)[0], "FAIL")

    def test_desktop_current_invocation_only(self):
        log = journal((90, "Device ready"), (91, "Status: Online"), (110, SECRET))
        with patch.object(check, "command", return_value=(0, log, SECRET)):
            self.assertEqual(check.desktop_online(active(), 120)[0], "WAIT")
            self.assertEqual(check.desktop_online(active(), 300)[0], "FAIL")
        log = journal((110, "Device ready"), (111, "Status: Online"), (112, SECRET))
        with patch.object(check, "command", return_value=(0, log, SECRET)):
            self.assertEqual(check.desktop_online(active(), 300)[0], "PASS")

    def test_desktop_offline_and_tls(self):
        log = journal((110, "Device ready"), (111, "Status: Online"), (112, "Status: Offline"))
        with patch.object(check, "command", return_value=(0, log, "")):
            self.assertEqual(check.desktop_online(active(), 300)[0], "FAIL")
        log = journal((110, "UNABLE_TO_GET_ISSUER_CERT_LOCALLY " + SECRET))
        with patch.object(check, "command", return_value=(0, log, "")):
            self.assertEqual(check.desktop_online(active(), 120)[0], "FAIL")
        with patch.object(check, "command", return_value=(1, SECRET, SECRET)):
            self.assertEqual(check.desktop_online(active(), 300)[0], "UNKNOWN")

    def test_container_grace_and_explicit_failure(self):
        for age, expected in ((649, "WAIT"), (2699, "WAIT"), (2700, "FAIL"), (None, "UNKNOWN")):
            self.assertEqual(check.container_status(("running", "starting", age, "unless-stopped"), 2700)[0], expected)
        for state, health in (("exited", "none"), ("restarting", "none"), ("running", "unhealthy")):
            self.assertEqual(check.container_status((state, health, 1, "unless-stopped"), 2700)[0], "FAIL")
        self.assertEqual(check.container_status(None, 2700)[0], "UNKNOWN")
        self.assertEqual(check.container_status(("running", "none", 1, "no"), 2700)[0], "FAIL")

    def test_docker_permissions_and_no_password(self):
        with patch.object(check, "command", return_value=(1, "", "permission denied " + SECRET)) as cmd:
            self.assertIsNone(check.container("qwen38"))
            self.assertEqual(cmd.call_args.args[0], "/usr/bin/docker")
            self.assertIsNone(check.container("qwen38", True))
            self.assertEqual(cmd.call_args.args[:3], ("/usr/bin/sudo", "-n", "/usr/bin/docker"))
            self.assertIn("--host=unix:///var/run/docker.sock", cmd.call_args.args)
        with patch.object(check, "command", return_value=(1, "", "Error: No such object: qwen38")):
            self.assertEqual(check.container("qwen38")[0], "missing")

    def test_http_and_model(self):
        for code, expected, starting, status in ((None, 200, True, "WAIT"), (503, 200, True, "WAIT"),
                                                (None, 200, False, "FAIL"), (401, 401, False, "PASS"),
                                                (200, 401, True, "FAIL"), (302, 200, True, "FAIL")):
            self.assertEqual(check.http_status(code, expected, starting)[0], status)
        self.assertTrue(check.model_matches({"data": [{"id": check.MODEL, "max_model_len": 65536}]}))
        self.assertFalse(check.model_matches({"data": [{"id": SECRET, "max_model_len": 65536}]}))
        self.assertFalse(check.model_matches({"data": SECRET}))

    def test_http_no_redirect_proxy_or_auth(self):
        with patch.object(check.http.client, "HTTPConnection") as connection:
            response = connection.return_value.getresponse.return_value
            response.status = 302
            self.assertEqual(check.http_get(8888, "/"), (302, None))
            connection.assert_called_once_with("127.0.0.1", 8888, timeout=5)
            connection.return_value.request.assert_called_once_with("GET", "/", headers={"Connection": "close"})
            connection.return_value.close.assert_called_once()
            response.read1.assert_not_called()

    def test_listener_does_not_expose_addresses(self):
        with patch.object(check, "command", return_value=(0, "LISTEN 0 128 0.0.0.0:8000 0.0.0.0:*", SECRET)):
            self.assertEqual(check.listener_status(check.PORTS)[0], "FAIL")
        with patch.object(check, "command", return_value=(0, "LISTEN 0 128 127.0.0.1:8000 0.0.0.0:*", SECRET)):
            self.assertEqual(check.listener_status(check.PORTS)[0], "PASS")

    def test_snapshot_and_secret_free_output(self):
        def fake_command(*args):
            if args[0].endswith("loginctl"):
                return 0, "yes\n", SECRET
            if args[0].endswith("journalctl"):
                return 0, journal((110, "Device ready"), (111, "Status: Online"), (112, SECRET)), SECRET
            return 0, "", SECRET
        def fake_http(port, path, read_json=False):
            if port == 4000:
                return 401, None
            return 200, {"data": [{"id": check.MODEL, "max_model_len": 65536}], "secret": SECRET}
        with patch.object(check, "unit", return_value=active()), patch.object(check, "boot_uptime", return_value=200), \
             patch.object(check, "container", return_value=("running", "healthy", 100, "unless-stopped")), \
             patch.object(check, "command", side_effect=fake_command), patch.object(check, "http_get", side_effect=fake_http) as http, \
             patch.object(sys, "argv", ["check", "--pilot"]), contextlib.redirect_stdout(io.StringIO()) as output:
            self.assertEqual(check.main(), 0)
            self.assertNotIn(SECRET, output.getvalue())
            self.assertIn("Overall: PASS", output.getvalue())
            self.assertEqual([c.args[:2] for c in http.call_args_list], [(4000, "/v1/models"), (8000, "/health"),
                              (8000, "/v1/models"), (8080, "/"), (8888, "/"), (18789, "/")])
        with patch.object(check, "snapshot", side_effect=RuntimeError(SECRET)), patch.object(sys, "argv", ["check"]), \
             contextlib.redirect_stdout(io.StringIO()) as output:
            self.assertEqual(check.main(), 3)
            self.assertNotIn(SECRET, output.getvalue())

    def test_pilot_dashboard_gate_and_exit_precedence(self):
        def fake_unit(name, user=False):
            info = active()
            if name.endswith("dashboard.service"):
                info["ActiveState"] = "failed"
            return info
        with patch.object(check, "unit", side_effect=fake_unit), patch.object(check, "boot_uptime", return_value=200), \
             patch.object(check, "container", return_value=("running", "none", 100, "unless-stopped")), \
             patch.object(check, "command", return_value=(0, "yes", "")), patch.object(check, "desktop_online", return_value=("PASS", "ok")), \
             patch.object(check, "listener_status", return_value=("PASS", "ok")), \
             patch.object(check, "http_get", side_effect=lambda port, path, *args: (401 if port == 4000 else 200,
                            {"data": [{"id": check.MODEL, "max_model_len": 65536}]})) as http:
            rows = check.snapshot(pilot=True)
            self.assertIn("REVIEW", [row[1] for row in rows])
            self.assertEqual(check.exit_status(rows), 3)
            self.assertNotIn(18789, [c.args[0] for c in http.call_args_list])
        self.assertEqual(check.exit_status([("a", "WAIT", "")]), 2)
        self.assertEqual(check.exit_status([("a", "WAIT", ""), ("b", "UNKNOWN", "")]), 3)
        self.assertEqual(check.exit_status([("a", "WAIT", ""), ("b", "FAIL", "")]), 1)


if __name__ == "__main__":
    unittest.main()
