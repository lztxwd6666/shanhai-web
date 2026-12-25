"""Offline tests for the Shanhai command front-end."""
import json
import os
import shlex
import shutil
import stat
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parent
HANDLERS = (
    "shanhai.py", "check_tasks.py", "dev.py", "dev_inputs.py", "dev_process.py", "dev_profile.py", "generate.py",
    "generate_handler.py", "schema_diff.py",
    "migrate.py", "migration_copy.py", "migration_schema.py", "moon_env.py", "new.py", "sqlite_snapshot.py", "workspace_plan.py",
)


class ShanhaiCliTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.parent = Path(directory.name)

    def tool(self, name, *args, env=None):
        return subprocess.run(
            [sys.executable, "-B", str(SCRIPTS / name), *args],
            capture_output=True,
            text=True,
            timeout=5,
            env=env,
        )

    def front(self, *args):
        return self.tool("shanhai.py", *args)

    def test_minimal_starter_works_without_moon_and_preserves_existing_destination(self):
        target = self.parent / "my-service"
        args = ("new", "--starter", "minimal", str(target))
        generated = self.tool("shanhai.py", *args, env={**os.environ, "PATH": ""})
        self.assertEqual(generated.returncode, 0, generated.stderr)
        self.assertEqual(
            {entry.name for entry in target.iterdir()},
            {"moon.mod", "moon.pkg", "main.mbt", "app_wbtest.mbt", "moon.work", "README.md", ".gitignore"},
        )
        self.assertIn('name = "local/my-service"', (target / "moon.mod").read_text())
        # Unified starter docs and stdout both describe a local workspace.
        # Every suggested Moon build/run/test command must avoid registry sync.
        readme = (target / "README.md").read_text(encoding="utf-8")
        self.assertIn("moon check . --target native --frozen", readme)
        self.assertIn("moon run . --target native --frozen", readme)
        self.assertIn("moon test . --target native --frozen", generated.stdout)
        self.assertIn("moon run . --target native --frozen", generated.stdout)
        self.assertIn("moon run . --target native --frozen -- --check-config", generated.stdout)
        self.assertIn("moon run . --target native --frozen -- --check-config", readme)
        self.assertIn("moon run . --target native --frozen -- --check-config --config ./listener.json", readme)
        self.assertNotIn("moon check . --target native\n", readme)
        self.assertNotIn("moon run . --target native\n", readme)
        members = json.loads((target / "moon.work").read_text().split("=", 1)[1])
        self.assertEqual((target / members[1]).resolve(), SCRIPTS.parent)
        deployed = target / "main.mbt"
        source = deployed.read_bytes()
        refused = self.front(*args)
        self.assertNotEqual(refused.returncode, 0)
        self.assertIn("refusing to overwrite", refused.stderr)
        self.assertEqual(deployed.read_bytes(), source)

    def test_minimal_readme_uses_the_paired_checkout_path(self):
        checkout = self.parent / "developer's Shanhai checkout"
        scripts = checkout / "scripts"
        scripts.mkdir(parents=True)
        for name in HANDLERS:
            shutil.copyfile(SCRIPTS / name, scripts / name)
        shutil.copytree(SCRIPTS / "scaffold", scripts / "scaffold")
        shutil.copyfile(SCRIPTS.parent / "moon.mod", checkout / "moon.mod")
        projects = self.parent / "project space" / "nested"
        projects.mkdir(parents=True)

        for target in (self.parent / "sibling-service", projects / "nested-service"):
            with self.subTest(target=target):
                created = subprocess.run(
                    [sys.executable, "-B", str(scripts / "shanhai.py"),
                     "new", "--starter", "minimal", str(target)],
                    capture_output=True, text=True, timeout=5,
                )
                self.assertEqual(created.returncode, 0, created.stderr)
                readme = (target / "README.md").read_text(encoding="utf-8")
                command, = (line for line in readme.splitlines() if " dev . " in line)
                # Shell interpretation, not just checking for familiar substrings.
                help_result = subprocess.run(
                    ["sh", "-c", command + " --help"], cwd=target,
                    capture_output=True, text=True, timeout=5,
                )
                self.assertEqual(help_result.returncode, 0, help_result.stderr)
                self.assertIn("foreground", help_result.stdout)
                argv = shlex.split(command)
                members = json.loads((target / "moon.work").read_text().split("=", 1)[1])
                self.assertEqual(argv, [
                    "python3", str(Path(members[1]) / "scripts/shanhai.py"),
                    "dev", ".", "--starter", "minimal", "--port", "8080",
                ])
                self.assertEqual((target / argv[1]).resolve(), scripts / "shanhai.py")

    def test_generate_handler_preview_and_exclusive_export(self):
        arguments = ("generate-handler", "--name", "catalog")
        preview = self.front(*arguments)
        self.assertEqual(preview.returncode, 0, preview.stderr)
        self.assertIn('app.try_get("/catalog/{id}"', preview.stdout)
        self.assertIn("inside minimal_app() in main.mbt", preview.stderr)
        self.assertIn("Return register_catalog(app) as the final expression", preview.stderr)
        self.assertEqual(list(self.parent.iterdir()), [])
        output = self.parent / "catalog.mbt"
        first = self.front(*arguments, "--output", str(output))
        self.assertEqual(first.returncode, 0, first.stderr)
        self.assertEqual(first.stdout, "")
        self.assertEqual(output.read_bytes(), preview.stdout.encode("ascii"))
        original = b"// local application edit\n"
        output.write_bytes(original)
        second = self.front(*arguments, "--output", str(output))
        self.assertEqual(second.returncode, 1, second.stderr)
        self.assertIn("refusing to overwrite", second.stderr)
        self.assertEqual(output.read_bytes(), original)
        self.assertEqual(list(self.parent.iterdir()), [output])

    def test_generate_handler_rejects_hidden_and_test_only_runtime_names(self):
        # MoonBit does not link test-only sources into the runtime program,
        # and the foreground watcher skips hidden sources.
        for filename in ("catalog_test.mbt", "catalog_wbtest.mbt", ".catalog.mbt"):
            with self.subTest(filename=filename):
                output = self.parent / filename
                refused = self.front("generate-handler", "--name", "catalog",
                                     "--output", str(output))
                self.assertEqual(refused.returncode, 2, refused.stderr)
                self.assertIn("runtime .mbt file", refused.stderr)
                self.assertEqual(refused.stdout, "")
                self.assertFalse(output.exists())
        self.assertEqual(list(self.parent.iterdir()), [])

    def test_help_lists_project_generation_and_check_options(self):
        top = self.front("--help")
        self.assertEqual(top.returncode, 0, top.stderr)
        self.assertIn("{new,generate,generate-handler,schema-diff,migrate,dev,inputs,tasks-check,workspace-plan,version}", top.stdout)
        starter = self.front("new", "--help")
        self.assertEqual(starter.returncode, 0, starter.stderr)
        self.assertIn("destination", starter.stdout)
        generate = self.front("generate", "--help")
        self.assertEqual(generate.returncode, 0, generate.stderr)
        self.assertIn("--sqlite", generate.stdout)
        self.assertIn("--output", generate.stdout)
        self.assertIn("--check", generate.stdout)
        handler = self.front("generate-handler", "--help")
        self.assertEqual(handler.returncode, 0, handler.stderr)
        self.assertIn("--name NAME", handler.stdout)
        self.assertIn("--output OUTPUT", handler.stdout)
        self.assertNotIn("--sqlite", handler.stdout)
        difference = self.front("schema-diff", "--help")
        self.assertEqual(difference.returncode, 0, difference.stderr)
        for flag in ("--from", "--to", "--table"):
            self.assertIn(flag, difference.stdout)
        self.assertNotIn("--apply", difference.stdout)
        migration = self.front("migrate", "--help")
        self.assertEqual(migration.returncode, 0, migration.stderr)
        self.assertIn("--step VERSION NAME SQL_FILE", migration.stdout)
        self.assertIn("--plan FILE", migration.stdout)
        self.assertIn("--review-copy NEW_FILE", migration.stdout)
        self.assertIn("--apply-copy NEW_FILE", migration.stdout)
        self.assertIn("--approve-review SHA256", migration.stdout)
        self.assertIn("--expect-schema SQLITE_FILE", migration.stdout)
        self.assertIn("--exit-code-on-pending", migration.stdout)
        development = self.front("dev", "--help")
        self.assertEqual(development.returncode, 0, development.stderr)
        self.assertIn("--port", development.stdout)
        self.assertIn("foreground", development.stdout)
        self.assertEqual(list(self.parent.iterdir()), [])
        inputs = self.front("inputs", "--help")
        self.assertEqual(inputs.returncode, 0, inputs.stderr)
        self.assertIn("--exit-code-on-change", inputs.stdout)
        tasks = self.front("tasks-check", "--help")
        self.assertEqual(tasks.returncode, 0, tasks.stderr)
        self.assertIn("--plan-against", tasks.stdout)

    def test_generate_and_migrate_reject_non_sqlite_backends_without_side_effects(self):
        cases = (
            ("generate", "--postgres", "--sqlite", "snap.sqlite3", "--table", "notes", "--name", "Note"),
            ("generate", "--mysql", "--sqlite", "snap.sqlite3", "--table", "notes", "--name", "Note"),
            ("migrate", "--postgres", "--sqlite", "snap.sqlite3", "--step", "1", "init", "init.sql"),
            ("migrate", "--mysql", "--sqlite", "snap.sqlite3", "--step", "1", "init", "init.sql"),
            ("generate", "--sqlite", "snap.sqlite3", "--table", "notes", "--name", "Note",
             "--output", "new.mbt", "--check", "old.mbt"),
            ("migrate", "--sqlite", "snap.sqlite3", "--step", "1", "init", "init.sql",
             "--review-copy", "a.sqlite3", "--apply-copy", "b.sqlite3"),
            *[
                ("migrate", "--sqlite", "snap.sqlite3", "--step", "1", "init", "init.sql",
                 "--exit-code-on-pending", mode, "a.sqlite3")
                for mode in ("--review-copy", "--apply-copy")
            ],
        )
        for command, *options in cases:
            with self.subTest(command=command, option=options[0]):
                result = self.front(command, *options)
                self.assertEqual(result.returncode, 2)
                self.assertEqual(result.stdout, "")
                self.assertTrue(result.stderr, result.stderr)
        self.assertEqual(list(self.parent.iterdir()), [])
        for command in ("generate", "migrate"):
            help_text = self.front(command, "--help").stdout
            self.assertIn("SQLite snapshots", help_text)
            self.assertNotIn("--postgres", help_text)
            self.assertNotIn("--mysql", help_text)

    def test_new_creates_a_checkable_tasks_project_without_moon(self):
        projects = self.parent / "projects with spaces"
        projects.mkdir()
        app = projects / "my-api"
        direct = self.parent / "legacy" / app.name
        direct.parent.mkdir()
        no_moon = {**os.environ, "PATH": str(self.parent / "no-executables")}

        generated = self.tool("shanhai.py", "new", app, env=no_moon)
        self.assertEqual(generated.returncode, 0, generated.stderr)
        self.assertEqual(generated.stdout.splitlines()[0], f"cd {shlex.quote(str(app))}")
        self.assertEqual([p.name for p in projects.iterdir()], [app.name])
        legacy = self.tool("new.py", direct, env=no_moon)
        self.assertEqual(legacy.returncode, 0, legacy.stderr)
        for result, target in ((generated, app), (legacy, direct)):
            readme = (target / "README.md").read_text(encoding="utf-8")
            moon_commands = [line for line in result.stdout.splitlines()
                             if line.startswith("moon test ") or " moon run " in line]
            self.assertEqual(len(moon_commands), 3)
            for line in moon_commands:
                self.assertIn("--frozen", line)
                self.assertIn(line + "\n", readme)
            command = shlex.split(result.stdout.splitlines()[-1])
            self.assertEqual(command, [
                "python3", str(SCRIPTS / "shanhai.py"), "dev", str(target), "--port", "8080",
            ])
        shared = [
            "moon.mod", "moon.work", "README.md", ".gitignore", ".moonignore",
            ".dockerignore", "cmd/main/moon.pkg", "cmd/main/main.mbt",
            "cmd/main/routes.mbt", "cmd/main/store.mbt", "cmd/main/tasks_wbtest.mbt",
        ]
        for name in shared:
            self.assertEqual((app / name).read_bytes(), (direct / name).read_bytes(), name)
        token = (app / ".local-token").stat()
        self.assertEqual((stat.S_IMODE(token.st_mode), token.st_size), (0o600, 65))
        report = self.tool(
            "shanhai.py", "tasks-check", app, "--dependency-plan", env=no_moon,
        )
        self.assertEqual(report.returncode, 0, report.stderr)
        checked = json.loads(report.stdout)
        self.assertTrue(checked["workspace_matches_checkout"])
        self.assertTrue(checked["dependency_plan"]["versions_match"])
        self.assertFalse((app / "_build").exists())

        sentinel = app / "keep.txt"
        sentinel.write_text("keep me\n", encoding="utf-8")
        duplicate = self.front("new", app)
        self.assertEqual(duplicate.returncode, 2)
        self.assertEqual(duplicate.stdout, "")
        self.assertIn("refusing to overwrite", duplicate.stderr)
        self.assertEqual(sentinel.read_text(encoding="utf-8"), "keep me\n")

    def test_inputs_preserves_standalone_output_and_exit_status(self):
        app = self.parent / "service with spaces"
        app.mkdir()
        (app / "moon.mod").write_text('name = "local/service"\n', encoding="utf-8")
        original = self.tool("dev_inputs.py", app)
        self.assertEqual(original.returncode, 0, original.stderr)
        snapshot = self.front("inputs", app)
        self.assertEqual(snapshot.returncode, 0, snapshot.stderr)
        self.assertEqual(snapshot.stdout, original.stdout)

        baseline = self.parent / "baseline.json"
        baseline.write_text(snapshot.stdout, encoding="utf-8")
        (app / "main.mbt").touch()
        options = (app, "--plan-against", baseline, "--exit-code-on-change")
        direct = self.tool("dev_inputs.py", *options)
        wrapped = self.front("inputs", *options)
        self.assertEqual(wrapped.returncode, 3, wrapped.stderr)
        self.assertEqual(wrapped.returncode, direct.returncode)
        self.assertEqual(wrapped.stdout, direct.stdout)
        self.assertEqual(json.loads(wrapped.stdout)["added"], ["main.mbt"])

        missing = self.front("inputs", self.parent / "missing")
        self.assertEqual(missing.returncode, 1)
        self.assertEqual(missing.stdout, "")
        misuse = self.front("inputs", app, "--exit-code-on-change")
        self.assertEqual(misuse.returncode, 2)
        self.assertIn("requires --plan-against", misuse.stderr)

    def test_tasks_check_preserves_standalone_output_with_plan(self):
        app = self.parent / "my-api"
        created = self.tool("new.py", app)
        self.assertEqual(created.returncode, 0, created.stderr)
        baseline = self.parent / "baseline.json"
        snapshot = self.tool("dev_inputs.py", app)
        self.assertEqual(snapshot.returncode, 0, snapshot.stderr)
        baseline.write_text(snapshot.stdout, encoding="utf-8")
        options = (app, "--plan-against", baseline)
        direct = self.tool("check_tasks.py", *options)
        wrapped = self.front("tasks-check", *options)
        self.assertEqual(wrapped.returncode, 0, wrapped.stderr)
        self.assertEqual(wrapped.returncode, direct.returncode)
        self.assertEqual(wrapped.stdout, direct.stdout)
        self.assertFalse(json.loads(wrapped.stdout)["plan"]["rebuild"])

    def test_version_matches_the_generated_dependency(self):
        version = self.front("version")
        self.assertEqual(version.returncode, 0, version.stderr)
        checkout = json.loads(version.stdout)
        self.assertEqual(checkout["module"], "lztxwd6666/shanhai-web")
        self.assertIn("version", checkout)
        app = self.parent / "my-api"
        generated = self.tool("new.py", app)
        self.assertEqual(generated.returncode, 0, generated.stderr)
        dependency = f'{checkout["module"]}@{checkout["version"]}'
        self.assertIn(json.dumps(dependency), (app / "moon.mod").read_text(encoding="utf-8"))

    def test_invalid_checkout_metadata_is_rejected_without_generation(self):
        checkout = self.parent / "checkout"
        shadow = checkout / "scripts"
        shadow.mkdir(parents=True)
        for name in HANDLERS:
            shutil.copyfile(SCRIPTS / name, shadow / name)
        manifest = checkout / "moon.mod"
        manifest.write_text('name = "lztxwd6666/shanhai-web"\nversion = "1.2.3-rc.1+local"\n', encoding="utf-8")

        def invoke(script, *args):
            return subprocess.run(
                [sys.executable, "-B", str(shadow / script), *args],
                capture_output=True, text=True, timeout=5,
            )

        supported = invoke("shanhai.py", "version")
        self.assertEqual(supported.returncode, 0, supported.stderr)
        self.assertEqual(json.loads(supported.stdout)["version"], "1.2.3-rc.1+local")
        with manifest.open("a", encoding="utf-8") as output:
            output.write('version = "1.2.4"\n')
        invalid = invoke("shanhai.py", "version")
        self.assertEqual(invalid.returncode, 1)
        self.assertEqual(invalid.stdout, "")
        self.assertIn("duplicate version declaration", invalid.stderr)
        target = self.parent / "not-created"
        generation = invoke("new.py", target)
        self.assertEqual(generation.returncode, 1)
        self.assertIn("duplicate version declaration", generation.stderr)
        self.assertFalse(target.exists())

        other = manifest.rename(checkout / "other.mod")
        manifest.symlink_to(other)
        linked = invoke("shanhai.py", "version")
        self.assertEqual(linked.returncode, 1)
        self.assertEqual(linked.stdout, "")
        self.assertIn("could not read moon.mod", linked.stderr)
        manifest.unlink()
        with manifest.open("wb") as output:
            output.truncate(64 * 1024 + 1)
        oversized = invoke("shanhai.py", "version")
        self.assertEqual(oversized.returncode, 1)
        self.assertEqual(oversized.stdout, "")
        self.assertIn("64 KiB", oversized.stderr)

    def test_unknown_command_does_not_generate_or_cache_anything(self):
        shadow = self.parent / "tools"
        shadow.mkdir()
        for name in HANDLERS:
            script = SCRIPTS / name
            if script.is_file():
                shutil.copyfile(script, shadow / name)
        target = self.parent / "not-created"
        result = subprocess.run(
            [sys.executable, str(shadow / "shanhai.py"), "not-a-command", target],
            capture_output=True,
            text=True,
            timeout=5,
            env={key: value for key, value in os.environ.items()
                 if key not in {"PYTHONDONTWRITEBYTECODE", "PYTHONPYCACHEPREFIX"}},
        )
        self.assertEqual(result.returncode, 2)
        self.assertIn("invalid choice", result.stderr)
        self.assertFalse(target.exists())
        self.assertFalse((shadow / "__pycache__").exists())


if __name__ == "__main__":
    unittest.main()
