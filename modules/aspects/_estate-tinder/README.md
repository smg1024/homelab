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
