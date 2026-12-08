#!/usr/bin/env bash
set -u
W=$1 BASE=$2 HEAD=$3 PROBE=$4 HTTP=$5 TLS_PORT=$6 TRUST=$7
if command -v cygpath >/dev/null; then
  W=$(cygpath -m "$W") BASE=$(cygpath -m "$BASE") HEAD=$(cygpath -m "$HEAD") PROBE=$(cygpath -m "$PROBE")
fi
HERE=$(cd "$(dirname "$0")" && pwd)
TLS=https://localhost:$TLS_PORT
PUBLIC=https://api.prod.lockbook.net/get-build-info
PY=python3
command -v python3 >/dev/null || PY=python
mkdir -p "$W" && cd "$W" || exit 1
fails=0

lb() {
  local dir=$1 bin=$2
  shift 2
  LOCKBOOK_PATH="$W/$dir" "$bin" "$@"
}

expect() {
  local want=$1 label=$2 outcome=ok
  shift 2
  "$@" >last.txt 2>&1 || outcome=fail
  if [ "$outcome" = "$want" ]; then
    echo "PASS $label ($outcome)"
  else
    echo "FAIL $label: wanted $want, got $outcome"
    fails=$((fails + 1))
  fi
  tail -n 4 last.txt | sed 's/^/    /'
  grep -m 3 -A 2 -i "panicked" last.txt | cut -c1-400 | sed 's/^/    | /' || true
}

echo "== plain http, both builds"
for v in base head; do
  bin=$BASE
  [ $v = head ] && bin=$HEAD
  expect ok "http $v account new" lb http-$v "$bin" account new "h$v$RANDOM" --api_url="$HTTP"
  expect ok "http $v new" lb http-$v "$bin" new /note.md
  expect ok "http $v sync" lb http-$v "$bin" sync
  expect ok "http $v account status" lb http-$v "$bin" account status
done

echo "== inspecting proxy with a private CA on $TLS"
cat >ca.cnf <<'X'
[req]
distinguished_name = dn
x509_extensions = v3
prompt = no
[dn]
CN = lb test inspection CA
[v3]
basicConstraints = critical,CA:TRUE
keyUsage = critical,keyCertSign,cRLSign
subjectKeyIdentifier = hash
X
cat >leaf.cnf <<'X'
[req]
distinguished_name = dn
prompt = no
[dn]
CN = localhost
X
printf 'subjectAltName = DNS:localhost,IP:127.0.0.1\nextendedKeyUsage = serverAuth\nbasicConstraints = CA:FALSE\n' >leaf.ext
openssl req -x509 -newkey rsa:2048 -nodes -keyout ca.key -out ca.pem -days 3 -config ca.cnf 2>/dev/null
openssl req -new -newkey rsa:2048 -nodes -keyout leaf.key -out leaf.csr -config leaf.cnf 2>/dev/null
openssl x509 -req -in leaf.csr -CA ca.pem -CAkey ca.key -CAcreateserial -out leaf.pem -days 3 -extfile leaf.ext 2>/dev/null
$PY "$HERE/tls-forward.py" leaf.pem leaf.key "$TLS_PORT" "${HTTP##*:}" &
FWD=$!
trap 'kill $FWD 2>/dev/null' EXIT
curl -sk --retry 30 --retry-connrefused --retry-delay 1 -o /dev/null "$TLS/get-build-info" || echo "FAIL proxy did not come up"

echo "== system roots as they are"
"$PROBE" "$PUBLIC" "$TLS/get-build-info"

echo "== CA not trusted by the system: both builds must refuse"
expect fail "untrusted base account new" lb tls0-base "$BASE" account new "ubase$RANDOM" --api_url="$TLS"
expect fail "untrusted head account new" lb tls0-head "$HEAD" account new "uhead$RANDOM" --api_url="$TLS"

echo "== trusting the CA ($TRUST)"
case "$TRUST" in
  env) export SSL_CERT_FILE="$W/ca.pem" ;;
  linux) sudo cp ca.pem /usr/local/share/ca-certificates/lb-test-inspection.crt && sudo update-ca-certificates >/dev/null ;;
  macos)
    sudo security authorizationdb write com.apple.trust-settings.admin allow 2>/dev/null
    sudo security add-trusted-cert -d -r trustRoot -k /Library/Keychains/System.keychain ca.pem
    ;;
  windows) certutil -addstore -f Root "$W/ca.pem" >/dev/null ;;
esac
echo "trust step exit: $?"

echo "== CA trusted by the system: base refuses, head connects"
expect fail "trusted base account new" lb tls1-base "$BASE" account new "tbase$RANDOM" --api_url="$TLS"
expect ok "trusted head account new" lb tls1-head "$HEAD" account new "thead$RANDOM" --api_url="$TLS"
expect ok "trusted head sync" lb tls1-head "$HEAD" sync
expect ok "trusted head account status" lb tls1-head "$HEAD" account status
"$PROBE" "$PUBLIC" "$TLS/get-build-info"

echo "== SSL_CERT_FILE pointing nowhere: head still works"
SSL_CERT_FILE="$W/missing.pem" expect ok "head sync, missing SSL_CERT_FILE" lb http-head "$HEAD" sync
SSL_CERT_FILE="$W/missing.pem" expect ok "head list, missing SSL_CERT_FILE" lb http-head "$HEAD" list
SSL_CERT_FILE="$W/missing.pem" expect ok "base list, missing SSL_CERT_FILE" lb http-base "$BASE" list

echo "== timings over plain http, alternating builds"
unset SSL_CERT_FILE
for cmd in "list" "sync" "account status"; do
  $PY "$HERE/timeit.py" "${ROUNDS:-15}" "$cmd" "$W/http-base" "$BASE" "$W/http-head" "$HEAD" $cmd
done

echo "failures: $fails"
exit $fails
