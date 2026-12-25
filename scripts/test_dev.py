"""Offline checks for the bounded, generated Tasks development inputs."""

import argparse
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

import dev
import dev_process
import new


class DevInputTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.project = self.root / "my-api"
        self.version = new.checkout_metadata(new.ROOT)["version"]
        new.prepare_starter(self.project, self.project, self.version)
        self.package = self.project / "cmd/main"

    def test_minimal_dev_stages_legacy_and_test_enabled_package_without_tests(self):
        minimal = self.root / "service"
        minimal.mkdir()
        new.prepare_minimal(minimal, minimal, self.version)
        manifest = minimal / "moon.pkg"
        with_tests = manifest.read_bytes()
        without_tests = (new.ROOT / "scripts/scaffold/moon.pkg.template").read_bytes()
        self.assertNotEqual(with_tests, without_tests)
        for index, package in enumerate((with_tests, without_tests)):
            manifest.write_bytes(package)
            picked = dev.watched(minimal, minimal=True)
            self.assertNotIn("app_wbtest.mbt", [stamp.path for stamp in picked])
            staged = self.root / f"stage-{index}"
            self.assertEqual(dev.stage_minimal(minimal, staged, picked), "local/service")
            self.assertEqual((staged / "moon.pkg").read_bytes(), without_tests)
            self.assertFalse((staged / "app_wbtest.mbt").exists())
            self.assertEqual(manifest.read_bytes(), package)

    def test_minimal_middleware_import_is_retained_without_whitebox_imports(self):
        minimal = self.root / "minimal-middleware"
        minimal.mkdir()
        new.prepare_minimal(minimal, minimal, self.version)
        package = minimal / "moon.pkg"
        runtime = (new.ROOT / "scripts/scaffold/moon.pkg.template").read_bytes()
        anchor = b'  "lztxwd6666/shanhai-web/server",\n'
        addition = b'  "lztxwd6666/shanhai-web/middleware",\n'
        middleware = runtime.replace(anchor, addition + anchor)
        for index, manifest in enumerate((middleware, middleware + new.MINIMAL_TEST_IMPORTS.encode("ascii"))):
            with self.subTest(index=index):
                package.write_bytes(manifest)
                stage = self.root / f"minimal-middleware-stage-{index}"
                dev.stage_minimal(minimal, stage, dev.watched(minimal, minimal=True))
                self.assertEqual((stage / "moon.pkg").read_bytes(), middleware)
                self.assertFalse((stage / "app_wbtest.mbt").exists())
                self.assertEqual(package.read_bytes(), manifest)
        package.write_bytes(runtime.replace(anchor, b'  "lztxwd6666/shanhai-web/template",\n' + anchor))
        with self.assertRaisesRegex(dev.DevError, "unchanged generated minimal input: moon.pkg"):
            dev.stage_minimal(minimal, self.root / "refused-minimal", dev.watched(minimal, minimal=True))

    def test_tracks_direct_sources_but_not_tests_or_unrelated_files(self):
        initial = dev.watched(self.project)
        (self.package / "tasks_wbtest.mbt").write_text("// tests only\n", encoding="utf-8")
        (self.project / "another.mbt").write_text("// outside the entry package\n", encoding="utf-8")
        (self.project / "notes.txt").write_text("ordinary notes\n", encoding="utf-8")
        self.assertEqual(dev.watched(self.project), initial)
        (self.package / "extra.mbt").write_text("// ordinary source\n", encoding="utf-8")
        updated = dev.watched(self.project)
        self.assertNotEqual(updated, initial)
        self.assertIn("cmd/main/extra.mbt", {entry.path for entry in updated})
        stage = self.root / "staged"
        dev.stage_sources(self.project, stage, updated)
        self.assertEqual((stage / "moon.work").read_text(), new.tasks_workspace_manifest(stage))
        self.assertEqual((stage / "cmd/main/extra.mbt").read_text(), "// ordinary source\n")
        self.assertFalse((stage / "cmd/main/tasks_wbtest.mbt").exists())
        self.assertFalse((stage / ".local-token").exists())
        self.assertFalse((stage / "another.mbt").exists())

    def test_staging_preserves_previous_canonical_entry_point(self):
        current = (self.package / "main.mbt").read_bytes()
        for fixture in ("main_before_existing_db.mbt.in", "main_before_tcp_preflight.mbt.in",
                        "main_before_listener_profile.mbt.in"):
            with self.subTest(fixture=fixture):
                previous = (new.EXAMPLE / fixture).read_bytes()
                self.assertNotEqual(previous, current)
                (self.package / "main.mbt").write_bytes(previous)
                stage = self.root / fixture
                dev.stage_sources(self.project, stage, dev.watched(self.project))
                self.assertEqual((stage / "cmd/main/main.mbt").read_bytes(), previous)
                self.assertEqual((self.package / "main.mbt").read_bytes(), previous)

    def test_staging_retains_canonical_first_party_import_variants(self):
        package = self.package / "moon.pkg"
        starter = package.read_bytes()
        anchor = b'  "lztxwd6666/shanhai-web/validation",\n'
        sse = b'  "lztxwd6666/shanhai-web/sse",\n'
        template = b'  "lztxwd6666/shanhai-web/template",\n'
        expected = tuple(
            starter.replace(anchor, additions + anchor, 1)
            for additions in (b"", sse, template, sse + template)
        )
        variants = dev.generated_package_variants(starter)
        self.assertEqual(variants, expected)
        for index, variant in enumerate(expected):
            with self.subTest(index=index):
                package.write_bytes(variant)
                stage = self.root / f"import-stage-{index}"
                dev.stage_sources(self.project, stage, dev.watched(self.project))
                self.assertEqual((stage / "cmd/main/moon.pkg").read_bytes(), variant)
                self.assertEqual(package.read_bytes(), variant)
                self.assertEqual((stage / "moon.mod").read_bytes(), (self.project / "moon.mod").read_bytes())

    def test_domain_package_is_watched_and_staged_with_generated_module(self):
        domain = self.project / "domain"
        domain.mkdir()
        manifest = b'supported_targets = "-all+native"\n'
        (domain / "moon.pkg").write_bytes(manifest)
        source = domain / "task_title.mbt"
        source.write_text('pub fn title() -> String { "today" }\n')
        package = self.package / "moon.pkg"
        main_manifest = package.read_bytes().replace(
            b'import {\n', b'import {\n  "local/my-api/domain",\n', 1,
        )
        package.write_bytes(main_manifest)
        before = dev.watched(self.project, with_domain=True)
        self.assertIn("domain/task_title.mbt", {entry.path for entry in before})
        source.write_text('pub fn title() -> String { "tomorrow" }\n')
        after = dev.watched(self.project, with_domain=True)
        self.assertNotEqual(before, after)
        stage = self.root / "staged-domain"
        self.assertEqual(dev.stage_sources(self.project, stage, after, with_domain=True),
                         "local/my-api")
        self.assertEqual((stage / "domain/moon.pkg").read_bytes(), manifest)
        self.assertEqual((stage / "domain/task_title.mbt").read_bytes(), source.read_bytes())
        self.assertEqual((stage / "cmd/main/moon.pkg").read_bytes(), main_manifest)
        self.assertNotIn("domain/task_title.mbt", {entry.path for entry in dev.watched(self.project)})
        for index in range(64 - len(after)):
            (domain / f"helper_{index}.mbt").write_text("// source\n")
        self.assertEqual(len(dev.watched(self.project, with_domain=True)), 64)

    def test_staging_keeps_declared_module_after_same_parent_rename(self):
        project = self.project.rename(self.root / "new-folder")
        stage = self.root / "staged"
        module = dev.stage_sources(project, stage, dev.watched(project))
        self.assertEqual(module, "local/my-api")
        self.assertEqual((stage / "moon.mod").read_bytes(), (project / "moon.mod").read_bytes())
        self.assertEqual((stage / "moon.work").read_text(), new.tasks_workspace_manifest(stage))

    def test_staging_uses_current_paired_checkout_version_without_rewriting_project(self):
        previous = "0.9.0" if self.version != "0.9.0" else "0.8.0"
        manifest = self.project / "moon.mod"
        original = new.tasks_manifest("my-api", previous).encode("utf-8")
        manifest.write_bytes(original)
        stage = self.root / "staged"
        self.assertEqual(dev.stage_sources(self.project, stage, dev.watched(self.project)),
                         "local/my-api")
        self.assertEqual(manifest.read_bytes(), original)
        self.assertEqual((stage / "moon.mod").read_text(), new.tasks_manifest("my-api", self.version))

    def test_input_limit_still_applies_to_selected_source_files(self):
        initial_count = len(dev.watched(self.project))
        for index in range(64 - initial_count):
            (self.package / f"extra_{index}.mbt").write_text("// source\n", encoding="utf-8")
        self.assertEqual(len(dev.watched(self.project)), 64)
        (self.package / "one_too_many.mbt").write_text("// source\n", encoding="utf-8")
        with self.assertRaisesRegex(dev.DevError, "64 files"):
            dev.watched(self.project)

    def test_generated_entry_point_and_manifests_must_be_unchanged(self):
        for index, name in enumerate(("moon.mod", "cmd/main/moon.pkg", "cmd/main/main.mbt")):
            path = self.project / name
            original = path.read_bytes()
            with self.subTest(name=name):
                path.write_bytes(original + b"\n")
                with self.assertRaisesRegex(dev.DevError, "unchanged generated Tasks input"):
                    dev.stage_sources(self.project, self.root / f"invalid-{index}", dev.watched(self.project))
            path.write_bytes(original)

    def test_workspace_format_can_change_but_members_stay_pinned(self):
        work = self.project / "moon.work"
        original = work.read_text(encoding="utf-8")
        formatted = original.replace("members = [", "members  =  [\n  ").replace("]", "\n]")
        work.write_text(formatted, encoding="utf-8")
        stage = self.root / "staged-workspace"
        dev.stage_sources(self.project, stage, dev.watched(self.project))
        self.assertEqual(work.read_text(encoding="utf-8"), formatted)
        self.assertEqual((stage / "moon.work").read_text(), new.tasks_workspace_manifest(stage))

        work.write_text('members = [".", "../other-checkout"]\n', encoding="utf-8")
        with self.assertRaisesRegex(dev.DevError, "unchanged generated Tasks input: moon.work"):
            dev.stage_sources(self.project, self.root / "invalid-workspace", dev.watched(self.project))

    def test_moon_formatted_workspace_stages_both_starters(self):
        minimal = self.root / "minimal"
        minimal.mkdir()
        new.prepare_minimal(minimal, minimal, self.version)
        for project, is_minimal in ((self.project, False), (minimal, True)):
            with self.subTest(project=project.name):
                work = project / "moon.work"
                member = json.dumps(new.tasks_workspace_members(project)[1], ensure_ascii=False)
                formatted = f'members = [\n  ".",\n  {member},\n]\n'
                work.write_text(formatted, encoding="utf-8")
                stage = self.root / f"formatted-{project.name}"
                inputs = dev.watched(project, minimal=is_minimal)
                stage_project = dev.stage_minimal if is_minimal else dev.stage_sources
                self.assertEqual(stage_project(project, stage, inputs), f"local/{project.name}")
                self.assertEqual((stage / "moon.work").read_text(), new.tasks_workspace_manifest(stage))
                self.assertEqual(work.read_text(), formatted)

    def test_captured_source_does_not_follow_a_replacement_symlink(self):
        initial = dev.watched(self.project)
        routes = self.package / "routes.mbt"
        other = self.root / "ordinary-source.mbt"
        routes.rename(other)
        routes.symlink_to(other)
        with self.assertRaises(OSError):
            dev.stage_sources(self.project, self.root / "stage", initial)
        with self.assertRaisesRegex(dev.DevError, "missing generated Tasks inputs"):
            dev.watched(self.project)

    def test_same_bytes_with_new_inode_are_still_a_new_input(self):
        initial = dev.watched(self.project)
        routes = self.package / "routes.mbt"
        replacement = self.package / "replacement"
        replacement.write_bytes(routes.read_bytes())
        os.replace(replacement, routes)
        self.assertNotEqual(dev.watched(self.project), initial)
        with self.assertRaisesRegex(dev.DevError, "input changed during capture"):
            dev.stage_sources(self.project, self.root / "stage", initial)

    def test_default_starter_infers_only_intact_minimal_layout(self):
        minimal = self.root / "minimal"
        minimal.mkdir()
        new.prepare_minimal(minimal, minimal, self.version)
        parser = argparse.ArgumentParser()
        dev.add_arguments(parser)
        # Exercise the real argument parser and report selection without
        # creating even a disposable wrong-profile token or process.
        def selected(project, flags=()):
            args = parser.parse_args([str(project), "--port", "8081", *flags])
            with patch.object(dev, "check_port"), patch.object(dev, "Foreground") as runner:
                self.assertEqual(dev.report(parser, args), 0)
            return runner.call_args.kwargs["minimal"]

        self.assertTrue(selected(minimal))
        self.assertFalse(selected(self.project))
        with patch.object(dev, "Foreground") as runner, patch("sys.stderr"):
            args = parser.parse_args([str(minimal), "--port", "8081", "--with-domain"])
            with self.assertRaises(SystemExit) as refusal:
                dev.report(parser, args)
            self.assertEqual(refusal.exception.code, 2)
            runner.assert_not_called()
        self.assertFalse(selected(minimal, ("--starter", "tasks")))
        self.assertTrue(selected(self.project, ("--starter", "minimal")))
        # A link is not a Tasks entry package; infer without following it.
        (minimal / "cmd").symlink_to(self.project / "cmd", target_is_directory=True)
        self.assertTrue(selected(minimal))
        (minimal / "cmd").unlink()
        partial = minimal / "cmd/main"
        partial.mkdir(parents=True)
        (partial / "moon.pkg").write_text('supported_targets = "-all+native"\n')
        # Do not switch away from Tasks just because one entry file is
        # temporarily missing during an edit.
        self.assertFalse(selected(minimal))
        (partial / "moon.pkg").unlink()
        self.assertTrue(selected(minimal))
        # A missing required minimal input retains the previous Tasks fallback.
        (minimal / "moon.work").unlink()
        self.assertFalse(selected(minimal))
        # When real Tasks and root package files coexist, retain Tasks priority.
        for name in ("moon.pkg", "main.mbt"):
            (self.project / name).write_bytes((minimal / name).read_bytes())
        self.assertFalse(selected(self.project))

    def test_dot_uses_the_current_generated_project(self):
        previous = Path.cwd()
        try:
            os.chdir(self.project)
            parser = argparse.ArgumentParser()
            args = argparse.Namespace(project=Path("."), port=8081, with_domain=False, starter="tasks")
            with patch.object(dev, "check_port") as port, patch.object(dev, "Foreground") as runner:
                self.assertEqual(dev.report(parser, args), 0)
            port.assert_called_once_with(8081)
            self.assertEqual(runner.call_args.args[0], self.project)
            runner.return_value.run.assert_called_once_with()
            runner.return_value.close.assert_called_once_with()
        finally:
            os.chdir(previous)

    def test_start_retries_one_superseded_build_but_not_compile_failure(self):
        initial = dev.watched(self.project)
        (self.package / "extra.mbt").write_text("// new edit\n", encoding="utf-8")
        latest = dev.watched(self.project)
        scratch = self.root / "test-scratch"
        scratch.mkdir()
        runner = dev.Foreground(self.project, scratch, 8081, dev.Control())
        stale = dev.BuildSuperseded("superseded")
        cases = (
            ([stale, None], [initial, latest, latest], latest, 2),
            ([stale, stale], [initial, latest, latest], dev.BuildSuperseded, 2),
            ([stale], [initial, latest, initial], dev.DevError, 1),
            ([dev.DevError("compile failed")], [initial], dev.DevError, 1),
        )
        for outcomes, snapshots, expected, count in cases:
            with self.subTest(outcomes=outcomes):
                with (patch.object(dev, "watched", side_effect=snapshots),
                      patch.object(runner, "rebuild", side_effect=outcomes) as rebuild,
                      patch.object(dev.time, "sleep"), patch.object(dev, "log")):
                    if isinstance(expected, type):
                        with self.assertRaises(expected):
                            runner.start()
                    else:
                        self.assertEqual(runner.start(), expected)
                self.assertEqual([call.args[0] for call in rebuild.call_args_list],
                                 [initial, latest][:count])

    def test_compiler_diagnostic_points_to_original_captured_source(self):
        staged = self.root / "private-stage"
        inputs = frozenset({"cmd/main/routes.mbt", "domain/task_title.mbt"})
        for path, expected in (
            (str(staged / "cmd/main/routes.mbt"), self.project / "cmd/main/routes.mbt"),
            ("domain/task_title.mbt", self.project / "domain/task_title.mbt"),
            (str(staged / "domain/not-captured.mbt"), None),
            ("../unrelated.mbt", None),
        ):
            with self.subTest(path=path):
                report = json.dumps({
                    "$message_type": "diagnostic", "level": "error",
                    "message": "Expr Type Mismatch", "path": path, "loc": "1:2",
                }).encode()
                actual = dev_process.compiler_error(report, staged, self.project, inputs)
                self.assertEqual(actual, f"{expected}:1:2: Expr Type Mismatch" if expected
                                 else "Expr Type Mismatch")

    def test_dev_reports_missing_moon_before_launch(self):
        missing = str(self.root / "no-toolchain")
        with patch.dict(os.environ, {"PATH": missing}), patch.object(dev_process.subprocess, "Popen") as launch:
            with self.assertRaisesRegex(dev.DevError, "Moon CLI not found on PATH"):
                dev_process.build(self.project, self.root / "target", "local/my-api", dev.Control(),
                                  project=self.project, inputs=frozenset())
        launch.assert_not_called()

    def test_invalid_port_and_user_commands_are_refused_before_launch(self):
        tool = Path(__file__).with_name("shanhai.py")
        for flags in ([], ["--port", "0"], ["--port", "8081", "--command", "other-program"]):
            completed = subprocess.run(
                [sys.executable, "-B", tool, "dev", self.project, *flags],
                capture_output=True, timeout=5,
            )
            self.assertEqual(completed.returncode, 2, completed.stderr)
            self.assertEqual(completed.stdout, b"")
        self.assertFalse((self.project / "_build").exists())


if __name__ == "__main__":
    unittest.main()
