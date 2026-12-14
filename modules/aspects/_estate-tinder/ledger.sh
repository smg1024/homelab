# Run locally as the dedicated cluster administrator after PostgreSQL is ready.
set -euo pipefail
for role in estate_setup estate_writer estate_reader; do
  if [[ $(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT 1 FROM pg_roles WHERE rolname='$role'") != 1 ]]; then
    createuser --no-superuser --no-createdb --no-createrole "$role"
  fi
done
if [[ $(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT 1 FROM pg_database WHERE datname='estate_ledger'") != 1 ]]; then
  createdb --owner=estate_setup estate_ledger
fi

# The operator binds an empty ledger separately. Never replace an existing binding.
verifier=$(cat "$CREDENTIALS_DIRECTORY/verifier")
[[ $verifier =~ ^SCRAM-SHA-256\$[0-9]+:[A-Za-z0-9+/=]+\$[A-Za-z0-9+/=]+:[A-Za-z0-9+/=]+$ ]]
export verifier
psql -Xq -v ON_ERROR_STOP=1 <<'SQL'
\getenv verifier verifier
ALTER ROLE estate_writer PASSWORD :'verifier';
SQL
