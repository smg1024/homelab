#!/usr/bin/env bash
# Run against the Nix output, with a private, disposable PostgreSQL 17 socket.
set -euo pipefail
# Keep operator database settings, OAuth keys and fixture flags out of this test.
for key in "${!ESTATE_@}" "${!PG@}"; do unset "$key"; done
unset DATA_GO_KR_SERVICE_KEY
root=$(mktemp -d /tmp/estate-test.XXXXXXXX)
api=""
cleanup() {
  if [[ -n "$api" ]]; then
    kill "$api" 2>/dev/null || true
    wait "$api" || true
  fi
  if [[ -e "$root/data/postmaster.pid" ]]; then
    pg_ctl -D "$root/data" -m fast -w stop
  fi
  rm -rf "$root"
}
trap cleanup EXIT
initdb -D "$root/data" --auth-local=peer --auth-host=reject -E UTF8 --locale=C >/dev/null
printf 'local all all peer map=estate\n' > "$root/data/pg_hba.conf"
printf 'estate %s %s\nestate %s estate-tinder\n' "$(id -un)" "$(id -un)" "$(id -un)" > "$root/data/pg_ident.conf"
pg_ctl -D "$root/data" -o "-h '' -k $root" -w start
createuser -h "$root" estate-tinder
createdb -h "$root" -O estate-tinder estate
export ESTATE_DATABASE_URL="postgresql+psycopg://estate-tinder@localhost/estate?host=$root"
estate-tinder alembic upgrade head
estate-tinder alembic upgrade head
ESTATE_CURSOR_SIGNING_KEY="disposable-only-0123456789abcdef0123456789" \
  estate-tinder uvicorn estate_api.app:create_app --factory --uds "$root/api.sock" --no-access-log &
api=$!
get() {
  curl --silent --show-error --max-time 5 --unix-socket "$root/api.sock" "http://localhost$1" "${@:2}"
}
for _ in {1..100}; do
  if [[ -S "$root/api.sock" ]]; then break; fi
  kill -0 "$api"
  sleep 0.2
done
get /health/ready --fail | jq -e '.status == "ready"'
[[ $(get /health/worker -o /dev/null -w '%{http_code}') == 503 ]]
estate-tinder estate_api.collector schedule-refreshes
DATA_GO_KR_SERVICE_KEY=synthetic estate-tinder estate_api.collector run --max-jobs 4 --max-requests-per-job 10 | jq -e '.state == "idle"'
get /health/worker --fail | jq -e '.status == "ready"'
get /v1/feed/query --fail --json '{"max_price_krw":"750000000"}' | jq -e '.items == []'
get /support --fail -o /dev/null
[[ $(get /v1/auth/challenges --json '{"provider":"google","platform":"ios"}' -o /dev/null -w '%{http_code}') == 503 ]]
