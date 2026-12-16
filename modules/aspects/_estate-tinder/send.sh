# Executed by the dedicated oneshot unit. Only the ciphertext goes to SSH stdin.
set -euo pipefail
umask 077
cd "$STATE_DIRECTORY"
archive="$STATE_DIRECTORY/backup.age"
rm -f -- "$archive" .estate-backup-*.partial
trap 'rm -f -- "$archive"' EXIT
details=$(estate-tinder estate_api.backup --output "$archive" \
  --recipient "$(cat "$CREDENTIALS_DIRECTORY/recipient")" --record-success)
stamp=$(python3 -c 'from datetime import datetime; import json,sys; print(int(datetime.fromisoformat(json.load(sys.stdin)["started_at"]).timestamp()))' <<<"$details")
size=$(stat -c %s "$archive")
digest=$(sha256sum < "$archive")
for attempt in 1 2; do
  if reply=$(
    { printf '%s %s %s\n' "$stamp" "$size" "${digest%% *}"; cat "$archive"; } |
      timeout 16m ssh -F /dev/null -T -i "$CREDENTIALS_DIRECTORY/sender" \
        -o BatchMode=yes -o IdentitiesOnly=yes -o ConnectTimeout=15 \
        -o GlobalKnownHostsFile=/dev/null -o StrictHostKeyChecking=yes \
        -o "UserKnownHostsFile=$CREDENTIALS_DIRECTORY/known-hosts" \
        "estate-inbox@$VAULT"
  ) && [[ "$reply" == stored ]]; then
    echo offsite_stored
    exit 0
  fi
  case "$reply" in
    offsite_conflict|offsite_full) echo "$reply" >&2; exit 1 ;;
  esac
  echo "offsite_transfer_failed attempt=$attempt" >&2
done
exit 1
