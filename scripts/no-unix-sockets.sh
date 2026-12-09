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

stress() { # label mode build
  local label=$1 mode=$2 build=$3
  local d="$W/stress-$label" d2="$W/stress-$label-second" errs="$W/stress-$label.err"
  mkdir -p "$d" "$d2"; : > "$errs"
  say "== 8 writers and a syncer on one data folder: $label"
  lb "$mode" "$build" "$d" account new "s$RANDOM$RANDOM" --api_url="$API_URL" > /dev/null 2>>"$errs" || echo "account new failed" >> "$errs"
  lb "$mode" "$build" "$d" new /stress/ > /dev/null 2>>"$errs" || echo "new failed" >> "$errs"
  local start=$SECONDS
  for w in 1 2 3 4 5 6 7 8; do
    (
      for i in 1 2 3 4 5 6 7 8 9 10 11 12; do
        echo "w$w i$i body" | lb "$mode" "$build" "$d" write "/stress/w$w/f$i.md" > /dev/null 2>>"$errs" || echo "write w$w f$i failed" >> "$errs"
        echo "shared from w$w i$i" | lb "$mode" "$build" "$d" write /stress/shared.md > /dev/null 2>>"$errs" || echo "shared write w$w i$i failed" >> "$errs"
      done
    ) &
  done
  (
    for s in 1 2 3 4 5 6 7 8; do
      lb "$mode" "$build" "$d" sync > /dev/null 2>>"$errs" || echo "sync $s failed" >> "$errs"
      sleep 0.5
    done
  ) &
  wait
  say "INFO $label: writers and syncer took $((SECONDS-start)) s"
  [ -s "$errs" ] && no "$label: no command failed: $(sort "$errs" | uniq -c | head -5 | tr '\n' ' ' | cut -c1-300)" || ok "$label: no command failed"
  expect_ok "$label: final sync" lb "$mode" "$build" "$d" sync
  expect_ok "$label: debug validate" lb "$mode" "$build" "$d" debug validate
  local n; n=$(lb "$mode" "$build" "$d" list -p -R /stress 2>/dev/null | grep -c '\.md$')
  [ "$n" = 97 ] && ok "$label: 97 documents listed" || no "$label: 97 documents listed, got $n"
  local bad=0
  for w in 1 2 3 4 5 6 7 8; do for i in 1 2 3 4 5 6 7 8 9 10 11 12; do
    [ "$(lb "$mode" "$build" "$d" cat "/stress/w$w/f$i.md" 2>&1)" = "w$w i$i body" ] || bad=$((bad+1))
  done; done
  [ "$bad" = 0 ] && ok "$label: all 96 documents hold what their writer wrote" || no "$label: $bad of 96 documents differ"
  local shared; shared=$(lb "$mode" "$build" "$d" cat /stress/shared.md 2>&1)
  echo "$shared" | grep -qE '^shared from w[1-8] i[0-9]+$' && ok "$label: shared document holds one writer's text" || no "$label: shared document is [$shared]"
  lb none "$build" "$d" account export --skip-check 2>/dev/null | LOCKBOOK_PATH="$d2" "$BIN/$build/lockbook" account import --api_url="$API_URL" > /dev/null 2>&1
  expect_ok "$label: second device syncs" lb none "$build" "$d2" sync
  n=$(lb none "$build" "$d2" list -p -R /stress 2>/dev/null | grep -c '\.md$')
  [ "$n" = 97 ] && ok "$label: second device lists 97 documents" || no "$label: second device lists 97 documents, got $n"
  bad=0
  for w in 1 2 3 4 5 6 7 8; do for i in 1 2 3 4 5 6 7 8 9 10 11 12; do
    [ "$(lb none "$build" "$d2" cat "/stress/w$w/f$i.md" 2>&1)" = "w$w i$i body" ] || bad=$((bad+1))
  done; done
  [ "$bad" = 0 ] && ok "$label: second device has all 96 documents intact" || no "$label: second device, $bad of 96 documents differ"
  [ "$(lb none "$build" "$d2" cat /stress/shared.md 2>&1)" = "$shared" ] && ok "$label: second device has the same shared document" || no "$label: second device's shared document differs"
  expect_ok "$label: second device debug validate" lb none "$build" "$d2" debug validate
}
stress "base, sockets allowed" none base
stress "head, sockets allowed" none head
stress "head, AF_UNIX refused" socket head

say "== lb-rs integration tests, head"
for mode in none socket; do
  log="$W/tests-$mode.txt"
  ( cd "$LBRS" && deny "$mode" "$BIN/head/integration" > "$log" 2>&1 )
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
