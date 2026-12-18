#!/bin/sh
# Optional developer verification, not CI. Run against a reviewed patched checkout:
#   sh scripts/load/tasks_cli_new_smoke.sh .
# Requires installed MoonBit, Python 3, Linux procfs, and owned IPv4 loopback.
# The native build, generator output and synthetic SQLite state stay in /tmp.
set -eu
[ "$#" -eq 1 ] || { printf '%s\n' 'usage: acceptance.sh <patched-checkout>' >&2; exit 2; }
root=$(cd "$1" && pwd)
work=$(mktemp -d /tmp/shanhai-new-acceptance.XXXXXX)
trap 'rm -rf -- "$work"' EXIT
mkdir -p "$work/projects with spaces" "$work/tmp"
export TMPDIR="$work/tmp"
app="$work/projects with spaces/my-api"
python3 -B "$root/scripts/shanhai.py" new "$app" > "$work/scaffold.log"
python3 -B "$root/scripts/shanhai.py" tasks-check "$app" --dependency-plan > "$work/plan.json"
python3 -B - "$app" "$root" "$work/plan.json" <<'PY'
import json, os, stat, sys
from pathlib import Path
app, root, plan = map(Path, sys.argv[1:])
copy = ('moon.pkg', 'main.mbt', 'routes.mbt', 'store.mbt', 'tasks_wbtest.mbt')
expected = {'moon.mod', 'moon.work', 'README.md', '.gitignore', '.moonignore',
            '.dockerignore', '.local-token', *(f'cmd/main/{name}' for name in copy)}
assert {p.relative_to(app).as_posix() for p in app.rglob('*') if p.is_file()} == expected
for name in copy:
    assert (app/'cmd/main'/name).read_bytes() == (root/'examples/tasks'/name).read_bytes()
assert (app/'README.md').read_bytes() == (root/'examples/tasks/README.md').read_bytes()
assert 'name = "local/my-api"' in (app/'moon.mod').read_text()
assert json.loads((app/'moon.work').read_text().split('=',1)[1]) == ['.', os.path.relpath(root,app)]
private = (app/'.local-token').stat()  # Metadata only; never read or print the token.
assert (stat.S_IMODE(private.st_mode),private.st_size) == (0o600,65)
checked = json.loads(plan.read_text())
assert checked['workspace_matches_checkout'] and checked['dependency_plan']['versions_match']
print('12 exact generated files, correct workspace and private token metadata')
PY
printf '%s\n' 'keep me' > "$app/preserve.txt"
status=0
python3 -B "$root/scripts/shanhai.py" new "$app" > "$work/duplicate.out" 2> "$work/duplicate.err" || status=$?
[ "$status" -eq 2 ]
[ ! -s "$work/duplicate.out" ]
grep -Fq 'refusing to overwrite' "$work/duplicate.err"
grep -Fxq 'keep me' "$app/preserve.txt"
printf '%s\n' 'Existing destination refused without overwriting sentinel'
(cd "$app"; timeout 45s moon build cmd/main --target native --frozen --deny-warn --target-dir "$work/target")
python3 -B - "$app" "$work" <<'PY'
import http.client, os, signal, socket, subprocess, sys, time
from pathlib import Path

app, work = map(Path, sys.argv[1:])
binary = work/'target/native/debug/build/local/my-api/cmd/main/main.exe'
database = work/'fixture-tasks.sqlite3'
assert not database.exists()
with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as reserve:
    reserve.bind(('127.0.0.1', 0))
    port = reserve.getsockname()[1]
endpoint = f'0100007F:{port:04X}'

def child_owns(process, state, peer=None):
    inodes = set()
    for fd in Path(f'/proc/{process.pid}/fd').iterdir():
        try:
            name = os.readlink(fd)
        except FileNotFoundError:
            continue
        if name.startswith('socket:['):
            inodes.add(name[8:-1])
    for line in Path(f'/proc/{process.pid}/net/tcp').read_text().splitlines()[1:]:
        row = line.split()
        if (len(row) > 9 and row[1] == endpoint and row[3] == state and row[9] in inodes
                and (peer is None or row[2] == peer)):
            return True
    return False

def wait_owner(process, state, peer=None):
    deadline = time.monotonic() + 2.5
    while time.monotonic() < deadline:
        if process.poll() is not None:
            raise RuntimeError(f'owned Tasks fixture exited with {process.returncode}')
        if child_owns(process, state, peer):
            return
        time.sleep(0.025)
    raise RuntimeError('could not verify child ownership of IPv4 loopback socket')

settings = {
    'PATH': '/usr/bin:/bin', 'SHANHAI_HOST': '127.0.0.1', 'SHANHAI_PORT': str(port),
    'SHANHAI_SHUTDOWN_TIMEOUT_MS': '2000', 'TASKS_DB': str(database),
    'TASKS_TOKEN': 'a' * 64,  # Synthetic fixture, not the generated or any real token.
}
with (work/'fixture-server.log').open('wb') as log:
    proc = subprocess.Popen([str(binary)], cwd=app, env=settings, stdout=log, stderr=log)
    try:
        wait_owner(proc, '0A')
        client = http.client.HTTPConnection('127.0.0.1', port, timeout=2)
        try:
            client.connect()
            peer_port = client.sock.getsockname()[1]
            wait_owner(proc, '01', f'0100007F:{peer_port:04X}')
            client.request('GET', '/readyz', headers={'Connection':'close'})
            with client.getresponse() as response:
                sample = (response.version, response.status, response.getheader('Content-Type'), response.read(16))
            assert sample == (11, 200, 'text/plain; charset=utf-8', b'ready'), sample
            assert database.is_file()
        finally:
            client.close()
    finally:
        if proc.poll() is None:
            proc.terminate()
            try:
                proc.wait(timeout=4)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait(timeout=2)
                raise RuntimeError('owned fixture did not stop via SIGTERM')
    assert proc.returncode in (0, -signal.SIGTERM), proc.returncode
print('One owned HTTP/1.1 GET /readyz: 200, text/plain; charset=utf-8, exact body ready')
print(f'Fixture reaped with status {proc.returncode}; this is not a graceful shutdown test.')
PY
