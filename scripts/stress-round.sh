#!/usr/bin/env bash
# stress-round.sh <lockbook> <work dir> <label> <block ipc: 0|1> <concurrent syncer: 0|1>
# LB_WRAP, when set, is a command prefix for every call on the first device (the seccomp filter).
set -u
LBBIN=$1; W=$2; label=$3; block=$4; syncer=$5
d="$W/$label"; d2="$W/$label-second"; errs="$W/$label.err"; rm -rf "$d" "$d2"; mkdir -p "$d" "$d2"; : > "$errs"
lb() { local dir=$1; shift; if [ "$dir" = "$d" ]; then LOCKBOOK_PATH="$dir" ${LB_WRAP:-} "$LBBIN" "$@"; else LOCKBOOK_PATH="$dir" "$LBBIN" "$@"; fi; }
if [ "$block" = 1 ]; then mkdir -p "$d/CoreV5" && : > "$d/CoreV5/ipc"; fi
lb "$d" account new "m$RANDOM$RANDOM" --api_url="$API_URL" > /dev/null 2>>"$errs" || echo "account new failed" >> "$errs"
echo "seed" | lb "$d" write /stress/shared.md > /dev/null 2>>"$errs" || echo "seed failed" >> "$errs"
for w in 1 2 3 4 5 6 7 8; do
  ( for i in 1 2 3 4 5 6 7 8 9 10 11 12; do
      echo "w$w i$i body" | lb "$d" write "/stress/w$w/f$i.md" > /dev/null 2>>"$errs" || echo "write-failed" >> "$errs"
      echo "shared from w$w i$i" | lb "$d" write /stress/shared.md > /dev/null 2>>"$errs" || echo "shared-write-failed" >> "$errs"
    done ) &
done
if [ "$syncer" = 1 ]; then
  ( for s in 1 2 3 4 5 6 7 8; do lb "$d" sync > /dev/null 2>>"$errs" || echo "sync-failed" >> "$errs"; sleep 0.5; done ) &
fi
wait
wf=$(grep -c "^write-failed" "$errs"); sw=$(grep -c "^shared-write-failed" "$errs"); sf=$(grep -c "^sync-failed" "$errs")
lb "$d" sync > /dev/null 2>&1; fs=$?
val=$(lb "$d" debug validate 2>&1 | sed -E 's/\x1b\[[0-9;]*m//g' | grep -vE "^\s+[0-9]+:|^\s+at |^$" | head -1 | cut -c1-60); val=${val:-clean}
n=$(lb "$d" list -p -R /stress 2>/dev/null | sed 's/ *$//' | grep -c '\.md$')
bad=0; for w in 1 2 3 4 5 6 7 8; do for i in 1 2 3 4 5 6 7 8 9 10 11 12; do [ "$(lb "$d" cat "/stress/w$w/f$i.md" 2>&1)" = "w$w i$i body" ] || bad=$((bad+1)); done; done
shared=$(lb "$d" cat /stress/shared.md 2>&1); echo "$shared" | grep -qE '^shared from w[1-8] i[0-9]+$' && sh=ok || sh="BAD[$shared]"
LOCKBOOK_PATH="$d" "$LBBIN" account export --skip-check 2>/dev/null | lb "$d2" account import --api_url="$API_URL" > /dev/null 2>&1
lb "$d2" sync > /dev/null 2>&1
n2=$(lb "$d2" list -p -R /stress 2>/dev/null | sed 's/ *$//' | grep -c '\.md$')
bad2=0; for w in 1 2 3 4 5 6 7 8; do for i in 1 2 3 4 5 6 7 8 9 10 11 12; do [ "$(lb "$d2" cat "/stress/w$w/f$i.md" 2>&1)" = "w$w i$i body" ] || bad2=$((bad2+1)); done; done
[ "$(lb "$d2" cat /stress/shared.md 2>&1)" = "$shared" ] && sh2=same || sh2=DIFFERS
socks=$(find "$d/CoreV5" -type s 2>/dev/null | wc -l | tr -d ' ')
echo "$label | write errs $wf, shared-write errs $sw, sync errs $sf | final sync exit $fs | validate: $val | listed $n/97, lost $bad/96, shared $sh | second device: listed $n2/97, lost $bad2/96, shared $sh2"
