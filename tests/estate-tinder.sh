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
  if [[ -e "$root/ledger/postmaster.pid" ]]; then
    pg_ctl -D "$root/ledger" -m fast -w stop
  fi
  rm -rf "$root"
}
trap cleanup EXIT
initdb -D "$root/data" --auth-local=peer --auth-host=reject -E UTF8 --locale=C >/dev/null
printf 'local all all peer map=estate\n' > "$root/data/pg_hba.conf"
printf 'estate %s %s\nestate %s estate-tinder\n' "$(id -un)" "$(id -un)" "$(id -un)" > "$root/data/pg_ident.conf"
printf 'estate %s estate_backup\n' "$(id -un)" >> "$root/data/pg_ident.conf"
pg_ctl -D "$root/data" -o "-h '' -k $root" -w start
createuser -h "$root" estate-tinder
createdb -h "$root" -O estate-tinder estate
export ESTATE_DATABASE_URL="postgresql+psycopg://estate-tinder@localhost/estate?host=$root"
estate-tinder alembic upgrade head
estate-tinder alembic upgrade head
python3 tests/estate-recovery.py
(
  export PGHOST="$root" PGDATABASE=postgres CREDENTIALS_DIRECTORY="$root/credentials"
  export STATE_DIRECTORY="$root/staging" VAULT=fixture
  export INBOX="$root/inbox" RECEIVER="$PWD/modules/aspects/_estate-tinder/archive.py"
  mkdir -m 0700 "$CREDENTIALS_DIRECTORY" "$STATE_DIRECTORY" "$INBOX" "$root/bin"
  createuser -g pg_read_all_data estate_backup
  psql -X -v ON_ERROR_STOP=1 -U estate-tinder -d estate -c 'GRANT INSERT(archive_bytes) ON local_backup_audit TO estate_backup'
  age-keygen -o "$root/identity" 2>/dev/null
  age-keygen -y "$root/identity" > "$CREDENTIALS_DIRECTORY/recipient"
  cat > "$root/bin/ssh" <<'SSH'
#!/usr/bin/env bash
set -euo pipefail
[[ "${!#}" == estate-inbox@fixture ]]
cd "$INBOX"
touch contacted
receipt=$(python3 -I "$RECEIVER" receive)
if [[ ! -f lost ]]; then touch lost; exit 1; fi
echo "$receipt"
SSH
  chmod +x "$root/bin/ssh"
  export PATH="$root/bin:$PATH"
  export ESTATE_DATABASE_URL="postgresql+psycopg://estate_backup@localhost/estate?host=$root"
  # A quarantined trial must never reach the vault or refresh the success clock.
  psql -Xqw -v ON_ERROR_STOP=1 -c "ALTER DATABASE estate SET estate.restore_blocked = 'on'"
  if bash modules/aspects/_estate-tinder/send.sh; then exit 1; fi
  [[ ! -e "$INBOX/contacted" && -z $(ls -A "$STATE_DIRECTORY") ]]
  [[ $(psql -XAtw -d estate -c 'SELECT count(*) FROM local_backup_audit') == 0 ]]
  psql -Xqw -v ON_ERROR_STOP=1 -c 'ALTER DATABASE estate RESET estate.restore_blocked'
  bash modules/aspects/_estate-tinder/send.sh
  [[ -f "$INBOX/contacted" && -f "$INBOX/lost" && -z $(ls -A "$STATE_DIRECTORY") ]]
  files=("$INBOX"/*.age)
  [[ ${#files[@]} == 1 ]]
  age -d -i "$root/identity" "${files[0]}" | pg_restore --list >/dev/null
  [[ $(psql -XAt -d estate -c 'SELECT count(*) FROM local_backup_audit') == 1 ]]

  # Use the production authentication rules in a separate disposable cluster.
  ESTATE_LEDGER_SOURCE_ID=$(psql -XAt -d estate -c 'SELECT id FROM deletion_ledger_source WHERE singleton')
  export ESTATE_LEDGER_SOURCE_ID
  initdb -D "$root/ledger" --auth-local=peer --auth-host=reject -E UTF8 --locale=C >/dev/null
  cp modules/aspects/_estate-tinder/ledger-hba.conf "$root/ledger/pg_hba.conf"
  printf '\nlocal all %s peer\n' "$(id -un)" >> "$root/ledger/pg_hba.conf"
  printf 'operator %s estate_setup\noperator %s estate_reader\n' "$(id -un)" "$(id -un)" > "$root/ledger/pg_ident.conf"
  PGPORT=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')
  export PGPORT
  pg_ctl -D "$root/ledger" -o "-p $PGPORT -h 127.0.0.1 -k $root" -w start
  psql -Xq -v ON_ERROR_STOP=1 -c "CREATE ROLE disposable PASSWORD 'synthetic'"
  psql -XAt -c "SELECT rolpassword FROM pg_authid WHERE rolname='disposable'" > "$CREDENTIALS_DIRECTORY/verifier"
  bash modules/aspects/_estate-tinder/ledger.sh
  export ESTATE_LEDGER_SETUP_URL="postgresql+psycopg://estate_setup@localhost/estate_ledger?host=$root&port=$PGPORT"
  estate-tinder estate_api.ledger_setup --initialize-empty | jq -e '.state == "ledger_initialized"'
  bash modules/aspects/_estate-tinder/ledger.sh
  if estate-tinder estate_api.ledger_setup --initialize-empty; then exit 1; fi
  [[ $(psql -XAt -U estate_reader -d estate_ledger -c 'SELECT count(*) FROM deletion_ledger_metadata') == 1 ]]
  if psql -X -U estate_reader -d estate_ledger -c 'UPDATE deletion_ledger_metadata SET singleton=true' 2>/dev/null; then exit 1; fi
  # A valid disposable password ensures only the transport rule denies reader TCP.
  psql -Xq -v ON_ERROR_STOP=1 -c "ALTER ROLE estate_reader PASSWORD 'synthetic'"
  export PGHOST=127.0.0.1 PGUSER=estate_writer PGDATABASE=estate_ledger PGPASSWORD=synthetic
  [[ $(psql -XAtw -c 'SELECT count(*) FROM deletion_ledger_metadata') == 1 ]]
  if PGPASSWORD=invalid psql -Xw -c 'SELECT 1' 2>/dev/null; then exit 1; fi
  if psql -Xw -U estate_reader -c 'SELECT 1' 2>/dev/null; then exit 1; fi
)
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
