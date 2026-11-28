# ADR 0002: nftables Dead-Man's Rollback and 1 GB RAM Coexistence Budget

## Context

Remote firewall and routing edits on single-uplink VPS nodes risk locking out SSH TCP 22, while running telemetry, BIRD, Routinator, FRR, strongSwan, SPIRE, and Envoy concurrently on 1024 MiB RAM risks OOM kills.

## Decision

1. Never execute an unguarded ruleset flush on a remote node. `scripts/nft-apply.sh` validates syntax with `nft -c -f`, saves `/root/nft-backup.nft`, arms `systemd-run --unit=nft-rollback --on-active=3min /usr/sbin/nft -f /root/nft-backup.nft`, loads the table-scoped ruleset atomically (`table inet filter` + `flush table inet filter` inside `nft -f`), and requires a fresh external operator SSH handshake (`ControlMaster=no`) against the public IP before stopping `nft-rollback.timer`.
2. Clamp TCP MSS in `nftables` `forward` (`tcp flags & (syn | rst) == syn tcp option maxseg size set rt mtu`) and set `net.ipv4.tcp_mtu_probing = 1` for MTU 1420 WireGuard transit.
3. Constrain steady-state RSS below 45% (<460 MiB on 1024 MiB hosts) with `zram-tools` (`zstd`, `50%`, priority `100`), a 1 GiB `/swapfile` (priority `10`), `vm.swappiness=60`, `ssh.service` `OOMScoreAdjust=-900`, bounded `journald` (`SystemMaxUse=64M`), and systemd `MemoryHigh`/`MemoryMax` limits.
4. Keep `wg-mgmt` (`10.200.0.0/24`), `node_exporter`, `victoriametrics`/`vmagent`, and `ssh.service` running across `baseline/stack-toggle.sh` transitions, and enforce mutually exclusive BFD UDP `3784` ownership between `bird` and `frr` (`bfdd`).
