"""Rehearse generating a typed model from the original Tasks schema on a new copy."""

from contextlib import closing, contextmanager
import hashlib
import json
import os
from pathlib import Path
import re
import signal
import socket
import sqlite3
import subprocess
import sys
import tempfile
import time
from types import SimpleNamespace

sys.dont_write_bytecode = True
from verify_dev import CLI, ROOT, check_task, create_task, development_command, owned_request, owns_socket

TOKEN = "a" * 64


def build(project, target):
    subprocess.run(
        ["moon", "build", "cmd/main", "--target", "native", "--frozen", "--deny-warn",
         "--target-dir", str(target)], cwd=project, check=True, timeout=45,
    )
    return target / "native/debug/build/local/owned-tasks/cmd/main/main.exe"


@contextmanager
def serving(binary, database):
    with socket.socket() as reserve:
        reserve.bind(("127.0.0.1", 0))
        port = reserve.getsockname()[1]
    env = {"PATH": os.defpath, "TASKS_TOKEN": TOKEN, "TASKS_DB": str(database),
           "SHANHAI_HOST": "127.0.0.1", "SHANHAI_PORT": str(port),
           "SHANHAI_SHUTDOWN_TIMEOUT_MS": "1500"}
    with subprocess.Popen([str(binary)], cwd=database.parent, env=env) as process:
        parent = SimpleNamespace(pid=os.getpid())
        try:
            deadline = time.monotonic() + 5
            while not owns_socket(process.pid, port, "0A"):
                if process.poll() is not None or time.monotonic() >= deadline:
                    raise RuntimeError("owned Tasks listener did not start")
                time.sleep(0.025)
            yield parent, process.pid, port
        finally:
            if process.poll() is None:
                process.send_signal(signal.SIGTERM)
                try:
                    process.wait(timeout=4)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait(timeout=2)


def cli(*args):
    return subprocess.check_output([*CLI, *map(str, args)], cwd=ROOT, timeout=85)


def seed(binary, database):
    with serving(binary, database) as peer:
        kept_location, kept = create_task(*peer, TOKEN)
        status, _, _, body = owned_request(
            *peer, "PATCH", kept_location, token=TOKEN, payload={"done": True},
        )
        assert (status, body) == (204, b"")
        kept = {**kept, "done": True}
        deleted_location, deleted = create_task(*peer, TOKEN)
        status, _, _, body = owned_request(*peer, "DELETE", deleted_location, token=TOKEN)
        assert (status, body) == (204, b"")
        check_task(*peer, TOKEN, kept_location, kept)
        return kept_location, kept, int(deleted["id"])


def snapshot(database, snapshot_file):
    with closing(sqlite3.connect(database.as_uri() + "?mode=ro", uri=True)) as source:
        with closing(sqlite3.connect(snapshot_file)) as target:
            source.backup(target)
            assert target.execute("PRAGMA journal_mode=DELETE").fetchone()[0] == "delete"


def prepare(project, root, source, destination):
    store = project / "cmd/main/store.mbt"
    original = store.read_text()
    sql, = re.findall(r'sql="(CREATE TABLE tasks [^"]+)"', original)
    first = root / "001.sql"
    first.write_text(sql)
    second = Path(__file__).with_name("strict_copy.sql")
    plan = ["--step", "1", "create_tasks", first, "--step", "2", "strict_tasks", second]
    before = source.read_bytes()
    review = json.loads(cli("migrate", "--sqlite", source, *plan, "--review-copy", destination))
    assert review["pending"] == [{"version": "2", "name": "strict_tasks"}]
    assert not destination.exists()
    result = json.loads(cli("migrate", "--sqlite", source, *plan, "--apply-copy", destination,
                            "--approve-review", review["review_sha256"]))
    assert result["applied"] == review["pending"]
    assert source.read_bytes() == before
    model = project / "cmd/main/task_row.mbt"
    call = ["generate", "--sqlite", destination, "--table", "tasks", "--name", "TaskRow"]
    assert cli(*call, "--output", model) == b""
    assert cli(*call, "--check", model) == b""
    # Keep the original migration bytes; add exactly the reviewed second step.
    insertion = f'    @db.Migration::new(version=2L, name="strict_tasks", sql={json.dumps(second.read_text())}),\n'
    assert original.count("  ]) catch {") == 1
    adapted = original.replace("  ]) catch {", insertion + "  ]) catch {", 1)
    # Use the generated model's schema and decoder; keep the app's public
    # string id and Boolean representation rather than exposing storage types.
    start = adapted.index("  @db.Table::new(")
    store.write_text(adapted[:start] + '''
  let schema = TaskRow::table_schema()
  @db.Table::new(
    name=schema.name,
    id_column=schema.id_column,
    columns=schema.columns(),
    decode=row => {
      guard (schema.decode)(row) is Some(task) else { return None }
      guard task.field_done == 0L || task.field_done == 1L else { return None }
      Some({ id: task.field_id.to_string(), title: task.field_title, done: task.field_done == 1L })
    },
  )
}
''')
    return first, second, model


def main():
    with tempfile.TemporaryDirectory(prefix="shanhai-tasks-strict-") as temporary:
        root = Path(temporary)
        project = root / "owned-tasks"
        development_command(project, ROOT)
        database = root / "original.sqlite3"
        source = root / "snapshot.sqlite3"
        destination = root / "strict.sqlite3"
        location, kept, high_id = seed(build(project, root / "target-original"), database)
        snapshot(database, source)
        before = source.read_bytes()
        original_bytes = database.read_bytes()
        with closing(sqlite3.connect(source.as_uri() + "?mode=ro", uri=True)) as data:
            assert data.execute("SELECT strict FROM pragma_table_list('tasks')").fetchone() == (0,)
            assert data.execute("SELECT seq FROM sqlite_sequence WHERE name='tasks'").fetchone() == (high_id,)
        first, second, model = prepare(project, root, source, destination)
        with serving(build(project, root / "target-strict"), destination) as peer:
            check_task(*peer, TOKEN, location, kept)
            new_location, new = create_task(*peer, TOKEN)
            assert int(new["id"]) == high_id + 1
            check_task(*peer, TOKEN, new_location, new)
        assert source.read_bytes() == before and database.read_bytes() == original_bytes
        with closing(sqlite3.connect(destination.as_uri() + "?mode=ro", uri=True)) as data:
            assert data.execute("SELECT strict FROM pragma_table_list('tasks')").fetchone() == (1,)
            assert data.execute("SELECT id,title,done FROM tasks ORDER BY id").fetchall() == [
                (int(kept["id"]), kept["title"], 1), (int(new["id"]), new["title"], 0),
            ]
            assert data.execute("SELECT version,checksum FROM schema_migrations ORDER BY version").fetchall() == [
                (1, hashlib.sha256(first.read_bytes()).hexdigest()),
                (2, hashlib.sha256(second.read_bytes()).hexdigest()),
            ]
        snapshot(destination, root / "after.sqlite3")
        assert cli("generate", "--sqlite", root / "after.sqlite3", "--table", "tasks",
                   "--name", "TaskRow", "--check", model) == b""
    print("Reviewed STRICT copy, generated schema/decoder, existing and new HTTP tasks, sequence and ledger verified")


if __name__ == "__main__":
    main()
