#!/usr/bin/env bash
set -euo pipefail
umask 077
dir=$(mktemp -d /tmp/shanhai-mariadb.XXXXXXXX)
sock="$dir/server.sock"
lib=/usr/lib/x86_64-linux-gnu/libmariadb.so.3
user=shanhai_fixture
release='1:10.11.14-0ubuntu0.24.04.1'
cleanup() {
  ret=$?
  trap - EXIT
  if [[ -n "${launcher:-}" ]]; then
    if [[ -S "$sock" ]]; then
      timeout 10 mariadb-admin --no-defaults --protocol=socket --socket="$sock" -u root shutdown || true
    fi
    if kill -0 "$launcher" 2>/dev/null; then kill -TERM "$launcher" 2>/dev/null || true; fi
    wait "$launcher" 2>/dev/null || true
  fi
  if [[ "$ret" != 0 && -f "$dir/server.log" ]]; then cat "$dir/server.log" >&2; fi
  rm -rf -- "$dir" # only the fresh container-private directory above
  exit "$ret"
}
trap cleanup EXIT
chown "$user" "$dir"
for pkg in libmariadb-dev libmariadb3 mariadb-client mariadb-server mariadb-server-core; do
  test "$(dpkg-query -W -f='${Version}' "$pkg")" = "$release"
  dpkg-query -W "$pkg"
done
test -r "$lib"
export CPATH=/usr/include/mariadb LD_LIBRARY_PATH=/usr/lib/x86_64-linux-gnu
fixture_env=(env PATH=/proof/moon/bin:/usr/bin:/bin MOON_HOME=/proof/moon
  "CPATH=$CPATH" "LD_LIBRARY_PATH=$LD_LIBRARY_PATH" "HOME=$dir/home")
cd /proof/source
runuser -u "$user" -- "${fixture_env[@]}" timeout 240 \
    bash /proof/preflight.sh /proof/source "$dir" "$lib"

# The selected test compiled and actually ran its no-connect control. Only now
# initialize the job-owned instance. The runtime container has no network.
timeout 90 mariadb-install-db --no-defaults --datadir="$dir/data" --user="$user" \
  --auth-root-authentication-method=socket --auth-root-socket-user=root --skip-test-db
runuser -u "$user" -- mariadbd --no-defaults --datadir="$dir/data" \
  --socket="$sock" --pid-file="$dir/server.pid" --skip-networking --log-error="$dir/server.log" &
launcher=$!
cli=(mariadb --no-defaults --protocol=socket "--socket=$sock" --batch --raw --skip-column-names)
ready=0
for attempt in {1..30}; do
  kill -0 "$launcher"
  if [[ -S "$sock" ]] && timeout 2 "${cli[@]}" -u root -e 'SELECT 1' >/dev/null 2>&1; then
    ready=1; break
  fi
  sleep 1
done
test "$ready" = 1
test -S "$sock" && test ! -L "$sock"
test "$(stat -c %u -- "$sock")" = "$(id -u "$user")"
test "$(timeout 5 "${cli[@]}" -u root -e 'SELECT @@skip_networking')" = 1
timeout 10 "${cli[@]}" -u root <<'SQL'
SELECT VERSION();
CREATE DATABASE shanhai_fixture;
CREATE TABLE shanhai_fixture.shanhai_bind_fixture (
  id BIGINT PRIMARY KEY, absent VARCHAR(8) NULL, empty_text VARCHAR(32) CHARACTER SET utf8mb4 NOT NULL,
  payload VARBINARY(32) NOT NULL
) ENGINE=InnoDB;
CREATE USER 'shanhai_fixture'@'localhost' IDENTIFIED VIA unix_socket;
GRANT INSERT, SELECT ON shanhai_fixture.shanhai_bind_fixture TO 'shanhai_fixture'@'localhost';
SQL
stmt_counts() {
  timeout 5 "${cli[@]}" -u root -e \
    "SHOW GLOBAL STATUS WHERE Variable_name IN ('Com_stmt_prepare','Com_stmt_execute','Com_stmt_close')" |
    awk '
      $1 == "Com_stmt_prepare" && $2 ~ /^[0-9]+$/ { p=$2; np++ }
      $1 == "Com_stmt_execute" && $2 ~ /^[0-9]+$/ { e=$2; ne++ }
      $1 == "Com_stmt_close" && $2 ~ /^[0-9]+$/ { c=$2; nc++ }
      END { if (np!=1 || ne!=1 || nc!=1 || NR!=3) exit 1; print p,e,c }
    '
}
before=$(stmt_counts)
read -r pb eb cb <<< "$before"
runuser -u "$user" -- "${fixture_env[@]}" \
  "SHANHAI_PREPARED_FIXTURE_SOCKET=$sock" "SHANHAI_PREPARED_FIXTURE_PROVIDER=$lib" \
  timeout 120 moon test db/mysql/prepared_fixture_test.mbt --target native --frozen --deny-warn \
    --filter 'held prepared adapter committed dual session' | tee "$dir/live-test.log"
grep -Fx 'PASS: Shanhai prepared adapter committed dual session' "$dir/live-test.log"
grep -Fx 'Total tests: 1, passed: 1, failed: 0.' "$dir/live-test.log"
after=$(stmt_counts)
read -r pa ea ca <<< "$after"
test "$((pa-pb))" -eq 4 && test "$((ea-eb))" -eq 4 && test "$((ca-cb))" -eq 4
# This independent third client did not participate in either adapter session.
seen=$(runuser -u "$user" -- timeout 5 "${cli[@]}" -u "$user" shanhai_fixture -e \
  "SELECT CONCAT_WS('|',id,absent IS NULL,HEX(empty_text),HEX(payload)) FROM shanhai_bind_fixture ORDER BY id")
want=$'-9223372036854775808|1||00FF4100\n9223372036854775807|1|4D6F6F6E42697420E697A5E69CAC|FF00427F'
test "$seen" = "$want"
printf '%s\n' "$seen"
printf 'PASS: separate CLI read exact committed rows; prepare=4 execute=4 close=4\n'
