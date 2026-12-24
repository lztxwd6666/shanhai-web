"""Project-local settings for the ordinary foreground dev command."""

import argparse
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

import dev


class DevProfileTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.project = Path(temporary.name) / "my-service"
        self.project.mkdir()
        self.profile = self.project / "shanhai.dev.json"
        self.cli = Path(__file__).with_name("shanhai.py")

    def configure(self, *flags):
        parser = argparse.ArgumentParser()
        dev.add_arguments(parser)
        args = parser.parse_args([str(self.project), *flags])
        with (patch.object(dev, "check_port") as check,
              patch.object(dev, "Foreground") as worker):
            self.assertEqual(dev.report(parser, args), 0)
            return check.call_args.args[0], worker.call_args.kwargs.get("limits")

    def test_project_port_and_limits_with_cli_precedence(self):
        self.profile.write_text(
            '{"port":8081,"max_connections":4,"idle_timeout_ms":99,'
            '"head_timeout_ms":111,"body_timeout_ms":222}'
        )
        expected = {"max_connections": 4, "idle_timeout_ms": 99,
                    "head_timeout_ms": 111, "body_timeout_ms": 222}
        self.assertEqual(self.configure(), (8081, expected))
        self.assertEqual(self.configure("--port", "8082"), (8082, expected))

    def test_absent_port_still_requires_explicit_cli_port(self):
        self.assertEqual(self.configure("--port", "65535"), (65535, {}))
        self.profile.write_text('{"max_connections":1}')
        self.assertEqual(self.configure("--port", "1024"), (1024, {"max_connections": 1}))
        result = subprocess.run(
            [sys.executable, "-B", self.cli, "dev", self.project],
            capture_output=True, timeout=5,
        )
        self.assertEqual(result.returncode, 2)
        self.assertIn(b"provide --port", result.stderr)

    def test_only_documented_json_types_and_members_are_accepted(self):
        cases = (
            '{"port":true}', '{"port":"8081"}', '{"port":1234.5}', '{"port":1023}',
            '{"port":65536}', '{"port":8081,"port":8082}', '{"max_connections":0}',
            '{"idle_timeout_ms":2147483648}', '{"host":"0.0.0.0"}',
            '{"TASKS_TOKEN":"not-a-setting"}', '{}[]', '[]', 'null', ' ' * 4097,
        )
        for entry in cases:
            with self.subTest(entry=entry[:60]):
                self.profile.write_text(entry)
                self.assert_start_rejected()

    def assert_start_rejected(self):
        # An explicit port must not hide a malformed project configuration.
        result = subprocess.run(
            [sys.executable, "-B", self.cli, "dev", self.project, "--port", "8082"],
            capture_output=True, timeout=5,
        )
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn(b"shanhai.dev.json", result.stderr)
        self.assertNotIn(b"token file:", result.stderr)

    def test_rejects_nonregular_symlink_and_non_utf8_input(self):
        self.profile.write_bytes(b"\xff")
        self.assert_start_rejected()
        self.profile.unlink()
        self.profile.symlink_to(self.project / "missing")
        self.assert_start_rejected()
        self.profile.unlink()
        os.mkfifo(self.profile)
        self.assert_start_rejected()


if __name__ == "__main__":
    unittest.main()
