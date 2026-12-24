"""Foreground dev supervises changes to non-secret limits, not listener identity."""

import argparse
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import Mock, patch

import dev


class ProfileReloadTests(unittest.TestCase):
    def test_profile_only_restarts_once_per_effective_change_without_a_build(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            project = root / "owned-tasks"
            project.mkdir()
            file = project / "shanhai.dev.json"
            file.write_text('{"port":8081,"max_connections":3}')
            parser = argparse.ArgumentParser()
            dev.add_arguments(parser)
            args = parser.parse_args([str(project)])
            observed = []
            # Each profile is observed for two normal polling intervals.
            edits = iter([
                ('{ "max_connections":3,"port":8081}', 1), None,
                ('{"port":8081,"max_connections":0}', 1), None,
                ('{"port":8082,"max_connections":8}', 1), None,
                ('{"port":8081,"max_connections":8}', 1), None,
                ('{"port":8081,"max_connections":8}', 2), None,
                ('{"port":8081}', 2), None,
            ])

            def tick(_):
                try:
                    edit = next(edits)
                except StopIteration:
                    raise dev.StopRequested
                if edit is not None:
                    content, launches = edit
                    self.assertEqual(len(observed), launches)
                    file.write_text(content)

            def compile_once(_stage, target, *_args, **_kwargs):
                target.mkdir()
                file = target / "program"
                file.write_bytes(b"fixture")
                return file

            def launch(_cmd, **kwargs):
                observed.append(kwargs["env"].copy())
                return Mock(pid=len(observed), poll=lambda: None)

            with (patch.object(dev, "check_port"), patch.object(dev, "watched", return_value=()),
                  patch.object(dev, "stage_sources", return_value="local/owned-tasks"),
                  patch.object(dev, "build", side_effect=compile_once) as build,
                  patch.object(dev.subprocess, "Popen", side_effect=launch),
                  patch.object(dev, "await_listener"), patch.object(dev, "stop_child"),
                  patch.object(dev.time, "sleep", side_effect=tick), patch.object(dev, "log")):
                self.assertEqual(dev.report(parser, args), 0)
            self.assertEqual(build.call_count, 1)
            self.assertEqual([row.get("SHANHAI_MAX_CONNECTIONS") for row in observed],
                             ["3", "8", None])
            for row in observed:
                self.assertEqual(row["TASKS_DB"], observed[0]["TASKS_DB"])
                self.assertEqual(row["TASKS_TOKEN"], observed[0]["TASKS_TOKEN"])
                self.assertEqual((row["SHANHAI_HOST"], row["SHANHAI_PORT"]),
                                 ("127.0.0.1", "8081"))

    def test_repaired_profile_retries_a_revision_discarded_during_compilation(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            profile = root / "shanhai.dev.json"
            profile.write_text('{"max_connections":1}')
            worker = dev.Foreground(root, root, 8081, dev.Control(), minimal=True,
                                    limits={"max_connections": 1})
            source = [dev.InputStamp("main.mbt", 1, 1, 1, 1, 1)]
            counts = []
            launches = []

            def compile_program(area, _inputs):
                counts.append(1)
                program = area / "built"
                program.write_bytes(b"fixture")
                if len(counts) == 2:
                    profile.write_text('{"max_connections":0}')
                return program

            ticks = iter(range(4))

            def tick(_):
                try:
                    index = next(ticks)
                except StopIteration:
                    raise dev.StopRequested
                if index == 0:
                    source[0] = dev.InputStamp("main.mbt", 2, 2, 2, 1, 1)
                    profile.write_text('{"max_connections":2}')
                if index == 2:
                    self.assertEqual((len(counts), len(launches)), (2, 1))
                    profile.write_text('{"max_connections":2}')

            def launch(_cmd, **kwargs):
                launches.append(kwargs["env"]["SHANHAI_MAX_CONNECTIONS"])
                return Mock(pid=len(launches), poll=lambda: None)

            with (patch.object(worker, "snapshot_inputs", side_effect=lambda: tuple(source)),
                  patch.object(worker, "compile", side_effect=compile_program),
                  patch.object(dev.subprocess, "Popen", side_effect=launch),
                  patch.object(dev, "await_listener"), patch.object(dev, "stop_child"),
                  patch.object(dev.time, "sleep", side_effect=tick), patch.object(dev, "log"),
                  self.assertRaises(dev.StopRequested)):
                worker.run()
            self.assertEqual((len(counts), launches), (3, ["1", "2"]))

    def test_cli_port_stays_pinned_while_valid_file_limits_change(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            file = root / "shanhai.dev.json"
            worker = dev.Foreground(root, root, 8081, dev.Control(), minimal=True)
            for data, expected in (({"port": 8082, "idle_timeout_ms": 8}, {"idle_timeout_ms": 8}),
                                   ({"port": 8083}, {})):
                file.write_text(json.dumps(data))
                self.assertEqual(worker.read_limits(), expected)
            file.unlink()
            self.assertEqual(worker.read_limits(), {})
            file.write_text('{"port":false}')
            with self.assertRaisesRegex(dev.DevError, "shanhai.dev.json"):
                worker.read_limits()


if __name__ == "__main__":
    unittest.main()
