# ADR 0001: BIRD 2 BGP Binding, RPKI Filter Ordering, and WireGuard Table = off

## Context

Running eBGP over per-peer WireGuard interfaces on 1 GB RAM Ubuntu 24.04 nodes introduces three common failure modes:

1. `wg-quick` inserts kernel routes from `AllowedIPs` by default. Setting `AllowedIPs = 0.0.0.0/0` so BGP can announce arbitrary prefixes causes `wg-quick` to inject a default route or hijack host routing unless suppressed.
2. BIRD 2 honors only one global `listen bgp address` statement, so multi-interface BGP nodes either bind wildcard sockets or fail to isolate sessions.
3. Evaluating `bgp_local_pref` or accepting RFC 8326 `(65535, 0)` before `roa_check()` allows `ROA_INVALID` routes to bypass RPKI rejection or override graceful shutdown preference.

## Decision

1. Set `Table = off` in every WireGuard interface config (`wg-mgmt`, `wg-edge-a`, `wg-edge-b`, `wg-a-b`). Use `AllowedIPs = 0.0.0.0/0` on routing tunnels so BIRD owns all dynamic kernel routes via `protocol kernel`.
2. Configure `strict bind yes;` paired with `local <wg_local_ip> as <ASN>;` inside each `protocol bgp` stanza, order `bird.service` after `wg-quick@wg-*.service`, and set `net.ipv4.ip_nonlocal_bind = 1` as a boot-race safeguard.
3. Run Routinator `0.16.x` on `vps1-hub` with `--no-rir-tals --exceptions=/etc/routinator/slurm.json --rtr 127.0.0.1:3323 --http 127.0.0.1:8323` (`packages.nlnetlabs.nl/linux/ubuntu noble main`). In `ebgp_import`, reject `ROA_INVALID` via `roa_check(rpki4, net, bgp_path.last_nonaggregated)` first, then evaluate `(65535, 0) ~ bgp_community` (`bgp_local_pref = 0; accept;`) before assigning default `bgp_local_pref = 100`.
4. Note on Routinator `0.16.x`: ASPA and BGPsec validation flags (`--disable-aspa`, `--disable-bgpsec`) remain documented for upstream compatibility when running against live RIR TALs, while the lab profile uses `--no-rir-tals` with deterministic RFC 8416 SLURM assertions.
5. Pre-create `/var/log/bird/bird.log` owned by `bird:bird` before `bird -p -c`, and grant explicit `LogsDirectory=bird` and `ReadWritePaths=/var/log/bird /run/bird` under `ProtectSystem=strict`.
