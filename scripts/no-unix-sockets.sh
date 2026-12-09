#!/usr/bin/env bash
# no-unix-sockets.sh <bin dir> <work dir> <lb-rs dir>
# bin dir holds base/lockbook, head/lockbook and head/integration (the lb-rs integration test binary).
set -u
BIN=$1; W=$2; LBRS=$3
HERE=$(cd "$(dirname "$0")" && pwd)
R="$W/result.txt"; : > "$R"
pass=0; fail=0
say() { echo "$*" | tee -a "$R"; }
ok() { say "PASS $1"; pass=$((pass+1)); }
no() { say "FAIL $1"; fail=$((fail+1)); }
tailmsg() { echo "$1" | sed -E 's/\x1b\[[0-9;]*m//g' | grep -v '^$' | tail -3 | tr '\n' ' ' | cut -c1-260; }
deny() { python3 "$HERE/deny-unix.py" "$@"; }
lb() { local mode=$1 build=$2 dir=$3; shift 3; LOCKBOOK_PATH="$dir" deny "$mode" "$BIN/$build/lockbook" "$@"; }
expect_ok() { local name=$1 out; shift; if out=$("$@" 2>&1); then ok "$name"; else no "$name: $(tailmsg "$out")"; fi; }
expect_err() { local name=$1 out; shift; if out=$("$@" 2>&1); then no "$name: it succeeded"; else ok "$name [$(tailmsg "$out")]"; fi; }

say "== the filter"
expect_err "socket mode refuses an AF_UNIX socket" deny socket python3 -c "import socket; socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM)"
expect_ok "socket mode allows an AF_INET socket" deny socket python3 -c "import socket; socket.socket(socket.AF_INET)"
expect_ok "socket mode allows socketpair" deny socket python3 -c "import socket; socket.socketpair()"
expect_err "all mode refuses socketpair" deny all python3 -c "import socket; socket.socketpair()"

say "== start-up"
for mode in socket all; do
  for build in base head; do
    d="$W/start-$build-$mode"; mkdir -p "$d"
    out=$(lb "$mode" "$build" "$d" account new "u$RANDOM$RANDOM" --api_url="$API_URL" 2>&1); code=$?
    say "INFO $build, $mode denied: account new exit $code [$(tailmsg "$out")]"
    out=$(lb "$mode" "$build" "$d" list 2>&1); code=$?
    say "INFO $build, $mode denied: list exit $code [$(tailmsg "$out")]"
  done
done
d="$W/start-base-socket2"; mkdir -p "$d"
expect_err "base cannot start with AF_UNIX sockets refused" lb socket base "$d" account new "u$RANDOM$RANDOM" --api_url="$API_URL"
d="$W/start-head-socket2"; mkdir -p "$d"
expect_ok "head creates an account with AF_UNIX sockets refused" lb socket head "$d" account new "u$RANDOM$RANDOM" --api_url="$API_URL"
grep -h "could not set up database notifications" -r "$d" 2>/dev/null | head -1 | sed -E 's/\x1b\[[0-9;]*m//g' | cut -c1-240 | sed 's/^/INFO log: /' | tee -a "$R"

say "== everyday commands, head, AF_UNIX sockets refused"
h() { lb socket head "$d" "$@"; }
expect_ok "new folder" h new /notes/
expect_ok "write" bash -c "echo 'todo body' | LOCKBOOK_PATH='$d' python3 '$HERE/deny-unix.py' socket '$BIN/head/lockbook' write /notes/todo.md"
expect_ok "sync" h sync
[ "$(h cat /notes/todo.md 2>&1)" = "todo body" ] && ok "cat returns what was written" || no "cat returns what was written"
expect_ok "list" h list -p -R /
expect_ok "debug validate" h debug validate
expect_ok "account status" h account status

round() { # label build mode syncer
  local label=$1 build=$2 mode=$3 syncer=$4 line
  if [ "$mode" = none ]; then line=$(bash "$HERE/stress-round.sh" "$BIN/$build/lockbook" "$W/rounds" "$label" 0 "$syncer" 2>&1)
  else line=$(LB_WRAP="python3 $HERE/deny-unix.py $mode" bash "$HERE/stress-round.sh" "$BIN/$build/lockbook" "$W/rounds" "$label" 0 "$syncer" 2>&1); fi
  say "INFO $line"
  if [ "$syncer" = 0 ]; then
    echo "$line" | grep -q "write errs 0, shared-write errs 0, sync errs 0 | final sync exit 0 | validate: clean" && echo "$line" | grep -q "listed 97/97, lost 0/96, shared ok | second device: listed 97/97, lost 0/96, shared same" && ok "$label: nothing lost, both devices agree" || no "$label: see the line above"
  fi
}
mkdir -p "$W/rounds"
say "== 8 writers on one data folder, synced afterwards"
for r in 1 2; do
  round "base-sockets-allowed-$r" base none 0
  round "head-sockets-allowed-$r" head none 0
  round "head-unix-refused-$r" head socket 0
done
say "== 8 writers and a concurrent syncer on one data folder"
for r in 1 2 3 4; do
  round "sync-base-sockets-allowed-$r" base none 1
  round "sync-head-sockets-allowed-$r" head none 1
  round "sync-head-unix-refused-$r" head socket 1
done

say "== lb-rs integration tests, head"
for mode in none socket; do
  log="$W/tests-$mode.txt"
  ( cd "$LBRS" && timeout 900 python3 "$HERE/deny-unix.py" "$mode" "$BIN/head/integration" > "$log" 2>&1 ); code=$?
  [ "$code" = 124 ] && say "INFO tests, mode $mode: stopped after 15 minutes; still running: $(grep -E 'has been running for over' "$log" | awk '{print $2}' | sort -u | tr '\n' ' ')"
  say "INFO tests, mode $mode: $(grep -E '^test result' "$log" | tail -1)"
  grep -E '^test .* FAILED$' "$log" | sed 's/^/INFO   /' | tee -a "$R"
done
expected="ipc_notification_tests::a_writer_process_notifies_before_closing_its_log_and_before_exit ipc_notification_tests::only_local_commits_send_notifications ipc_notification_tests::socket_notifications_catch_up_without_a_caller_transaction"
got=$(grep -E '^test .* FAILED$' "$W/tests-socket.txt" | awk '{print $2}' | sort | tr '\n' ' ' | sed 's/ $//')
grep -qE '^test result: ok' "$W/tests-none.txt" && ok "every test passes with sockets allowed" || no "every test passes with sockets allowed"
[ "$got" = "$expected" ] && ok "with AF_UNIX refused only the three socket notification tests fail" || no "with AF_UNIX refused the failures are [$got]"
grep -qE '^test ipc_notification_tests::init_succeeds_without_a_notification_socket \.\.\. ok' "$W/tests-socket.txt" && ok "the new test passes with AF_UNIX refused" || no "the new test passes with AF_UNIX refused"

say "passes: $pass"
say "failures: $fail"
