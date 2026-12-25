"""Offline checks of the Tasks deployment launcher with a non-serving fixture."""
import os
import subprocess
import tempfile
import unittest
from pathlib import Path

DEPLOY = Path(__file__).resolve().parents[1] / "docs" / "deploy"
LAUNCHER = DEPLOY / "shanhai-tasks-start.sh"
TOKEN = "0123456789abcdef" * 4


class TasksDeployLauncherTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.credential_dir = self.root / "fixture credentials"
        self.credential_dir.mkdir()
        self.credential = self.credential_dir / "tasks-token"
        self.credential.write_text(TOKEN + "\n", encoding="utf-8")
        self.credential.chmod(0o600)
        self.state = self.root / "fixture state"
        self.state.mkdir()
        self.profile = self.root / "listener's settings.json"
        self.profile.write_text('{"port":8081}', encoding="utf-8")
        self.app = self.root / "fixture executable"
        self.app.write_text(
            "#!/bin/sh\n"
            "set -eu\n"
            "[ \"$TASKS_TOKEN\" = \"$EXPECTED_TOKEN\" ]\n"
            "[ \"$TASKS_DB\" = \"$STATE_DIRECTORY/tasks.sqlite3\" ]\n"
            "[ \"$SHANHAI_PORT\" = 8080 ]\n"
            "case \"$#:${1-}:${2-}\" in\n"
            "  0::) printf '%s\\n' 'fixture normal argv' ;;\n"
            "  1:--check-config:) printf '%s\\n' 'fixture preflight argv' ;;\n"
            "  2:--config:*) [ \"$2\" = \"$EXPECTED_PROFILE\" ] ; printf '%s\\n' 'fixture profile argv' ;;\n"
            "  3:--check-config:--config) [ \"$3\" = \"$EXPECTED_PROFILE\" ] ; printf '%s\\n' 'fixture profile preflight argv' ;;\n"
            "  *) exit 91 ;;\n"
            "esac\n"
            "exit \"${FIXTURE_STATUS:-0}\"\n",
            encoding="utf-8",
        )
        self.app.chmod(0o700)

    def launch(self, *args, **overrides):
        settings = {
            "PATH": os.defpath,
            "CREDENTIALS_DIRECTORY": str(self.credential_dir),
            "STATE_DIRECTORY": str(self.state),
            "SHANHAI_PORT": "8080",
            "EXPECTED_TOKEN": TOKEN,
            "EXPECTED_PROFILE": str(self.profile),
            **overrides,
        }
        return subprocess.run(
            ["/bin/sh", str(LAUNCHER), str(self.app), *args],
            env=settings,
            capture_output=True,
            text=True,
            timeout=3,
        )

    def test_preflight_uses_the_same_environment_and_never_touches_state(self):
        before = self.credential.read_bytes()
        normal = self.launch()
        self.assertEqual((normal.returncode, normal.stdout), (0, "fixture normal argv\n"))
        preflight = self.launch("--check-config")
        self.assertEqual((preflight.returncode, preflight.stdout), (0, "fixture preflight argv\n"))
        self.assertEqual(preflight.stderr, "")
        self.assertNotIn(TOKEN, preflight.stdout)
        self.assertNotIn(str(self.state), preflight.stdout)
        self.assertEqual(self.credential.read_bytes(), before)
        self.assertEqual(list(self.state.iterdir()), [])

    def test_explicit_profile_reaches_same_launcher_preflight_and_start(self):
        before = self.profile.read_bytes()
        normal = self.launch("--config", str(self.profile))
        self.assertEqual((normal.returncode, normal.stdout), (0, "fixture profile argv\n"))
        checked = self.launch("--check-config", "--config", str(self.profile))
        self.assertEqual((checked.returncode, checked.stdout), (0, "fixture profile preflight argv\n"))
        self.assertEqual(checked.stderr, "")
        self.assertEqual(self.profile.read_bytes(), before)
        self.assertEqual(list(self.state.iterdir()), [])

    def test_preflight_checks_the_credential_and_propagates_app_status(self):
        propagated = self.launch("--check-config", FIXTURE_STATUS="7")
        self.assertEqual(propagated.returncode, 7, propagated.stderr)
        self.credential.write_text("not-a-token\n", encoding="utf-8")
        failed = self.launch("--check-config")
        self.assertEqual(failed.returncode, 1, failed.stderr)
        self.assertEqual(failed.stdout, "")
        self.assertIn("credential must contain 64 hex characters", failed.stderr)
        self.assertNotIn("not-a-token", failed.stderr)

    def test_other_flags_are_rejected_before_running_the_fixture(self):
        for args in (
            ("--check-confgi",), ("--check-config", "extra"), ("--config",),
            ("--check-config", "--config"), ("--config", str(self.profile), "--check-config"),
            ("--check-config", "--config", str(self.profile), "extra"),
            ("--config:mistyped", str(self.profile)),
            ("--check-config:--config", str(self.profile), ""),
        ):
            with self.subTest(args=args):
                refused = self.launch(*args, CREDENTIALS_DIRECTORY="", STATE_DIRECTORY="")
                self.assertEqual(refused.returncode, 2, refused.stderr)
                self.assertEqual(refused.stdout, "")
                self.assertIn("usage:", refused.stderr)

    def test_systemd_calls_preflight_via_the_same_installed_launcher(self):
        unit = (DEPLOY / "shanhai-tasks.service").read_text(encoding="utf-8").splitlines()
        preflight = next((line.split("=", 1)[1] for line in unit if line.startswith("ExecStartPre=")), None)
        startup = next(line.removeprefix("ExecStart=") for line in unit if line.startswith("ExecStart="))
        self.assertEqual(preflight, startup + " --check-config")


if __name__ == "__main__":
    unittest.main()
