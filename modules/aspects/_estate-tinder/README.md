# Estate Tinder on Alfheim

This is a private test deployment. The public homelab repo contains a revision and a Nix hash. Keep the application, user data and plaintext configuration out of this repo and public CI logs.

## Source and checks

1. Push the chosen revision to the private application repository. Keep a branch or tag for reproducible builds. To update `source.json`, use the full commit ID and the NAR hash of a clean `git archive` extracted without its top directory. Check the result against GitHub before opening a PR.
2. Set the homelab Actions repository secret `ESTATE_TINDER_READ` to a fine-grained token restricted to the estate-tinder repository with read-only Contents permission. Rotate before expiry. Only the Alfheim prefetch step needs it. Review changes to workflows and the prefetch script before running them with this credential. Forks without access cannot build Alfheim.
3. On a trusted ARM machine with `gh` authenticated for the private repo, run from the homelab root

```sh
bash modules/aspects/_estate-tinder/prefetch.sh
nix flake check --no-build
nix flake show --all-systems
nix develop .#estate-tinder-test --command bash tests/estate-tinder.sh
```

Prefetch adds the tracked private tree to the local Nix store, readable by local users. Use isolated runners and keep this closure out of public caches. The installed package includes the backend, policy and migrations. The test uses a disposable PostgreSQL 17 cluster, synthetic keys and an empty queue.

## Before merging

- Check all three host builds. Merging to main switches the fleet. Obtain rollout approval first.
- Use `sops secrets/estate-tinder.yaml` for the two systemd environment files. Keep signing and encryption keys stable. Only the collector gets the data API key. Login stays unavailable until provider settings are provisioned. Keep development fixtures disabled.
- Resolve `estate-tinder-backend.ridewithmin.com` to the Tailscale address of yggdrasil in [network.nix](network.nix) via split DNS or a DNS-only A record. Caddy uses DNS validation. Do not add a tunnel route or public firewall rule. Check that the tailnet permits clients to reach the edge on 443 and the edge to reach Alfheim on the configured port.
- For updates to a populated database, verify a restorable backup and schema compatibility first. The separate cluster lives under `/var/lib/estate-tinder-db`. A Nix generation rollback does not undo migrations. Stop the rollout on migration failure and review the database before retrying.

## After an approved rollout

Check these on Alfheim

```sh
systemctl status estate-tinder-{db,migrate,api,monitor}.service estate-tinder-ingress.socket
systemctl list-timers 'estate-tinder-*'
sudo journalctl --namespace=estate-tinder -u estate-tinder-monitor.service --since '15 minutes ago'
```

Expect successful migration before API start, separate scheduler and collector timers, and a health report every five minutes. The monitor restarts after six minutes of silence. Its journal namespace has a 14-day retention setting and a 128 MiB cap. Alerts are local. Check for repeated restarts as well as unhealthy samples.

From a tailnet client, after the first worker run

```sh
curl -fsS https://estate-tinder-backend.ridewithmin.com/health/ready
curl -fsS https://estate-tinder-backend.ridewithmin.com/health/worker
```

Both should return `{"status":"ready"}`. Verify that direct access to the Alfheim port from a non-edge client and access from outside the tailnet both fail. The empty queue creates no seed data. Verify a real source and authenticated native clients separately before expanding access.

## Recovery rollout

The three switches in [network.nix](network.nix) are off. Merging still changes the application pin and switches the fleet. Require approval before merging, provisioning, binding the ledger or transferring data. Never put a recovery identity in SOPS, on either node, in CI or in the Nix store. Keep the operator's age identity and recovery copy separate from host keys.

1. Check Midgard free space, snapshots, retention and independent ledger recovery. Its two state directories share a disk. Restrict tailnet access to Alfheim for the ledger port and the backup login. Verify the Midgard SSH host key independently.
2. Prepare `secrets/estate-recovery-midgard.yaml` using SOPS. Under `recovery`, store a dedicated PostgreSQL SCRAM `verifier` and the transfer public key as `authorized-key` with `from="<Alfheim tailnet IP>",restrict`. Enable `provisionVault` first. Check the dedicated PostgreSQL 17 cluster and the inbox. Expect a missing backup alert until the first transfer. Keep expiry running when pausing transfers.
3. Only on a verified first installation, bind the empty database with the private application runbook. The operator can forward a local PostgreSQL socket inside a private temporary directory to `/run/estate-tinder-ledger/.s.PGSQL.5549` over SSH as poby. Peer mapping grants access as `estate_setup` or `estate_reader`. Use the latter for recovery checks. Stop on a lost binding, unexpected contents or uncertain history. Reconcile outstanding operations before switching on publication.
4. Use SOPS for `secrets/estate-recovery-alfheim.yaml`. Under `recovery`, set `publisher` to the API environment file containing only `ESTATE_DELETION_LEDGER_URL` for `estate_writer` at the vault address and port. Enable `publishLedger` after testing access and rejection paths. Only the API reads it. Never give the service operator credentials.
5. Set `recipient` to the operator's public age recipient, `sender` to the dedicated SSH private key and `known-hosts` to the verified entry for the Midgard tailnet IP. Test with synthetic records and obtain storage approval before enabling `sendBackups`. Inspect the first transfer and expiry. The timer runs at 03:15 KST. A failed transfer retries once with the same ciphertext. The local audit records only encryption.

The restricted SSH command receives a timestamp, byte count, SHA-256 and at most 4 GiB of ciphertext. The file in `/var/lib/estate-tinder-backups` is the receipt. Its name encodes the source start time and digest. Size and last write time record bytes and receipt time. Only a synced file and directory produce a successful reply. Expiry is seven days from source start, checked every minute. The sweep checks the age header, age of the newest snapshot (26 hours), and disk usage (80%). Check failed units and the estate-tinder journal namespace on both hosts. These alerts are local.

The inbox holds up to eight archives for seven daily runs and one overlap. A new upload must leave at least 2 GiB free at admission. Review both thresholds against actual disk use before enabling. Check `offsite_full` and `offsite_conflict` on the sender. Retries verify both streams without staging another copy. A slow sender only defers cleanup of partial files.

Before recovery, recheck the digest and decrypt in isolation. Verify contents, apply the independent ledger, reconcile surviving and deleted records, and exercise the clients before considering resumption. Keep traffic and background jobs blocked until operator approval. A receipt alone establishes neither recoverability nor erasure. Check remaining copies separately. Preserve both state directories and the ledger binding across rollbacks.
