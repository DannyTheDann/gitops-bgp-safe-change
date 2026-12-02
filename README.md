# gitops-bgp-safe-change

GitOps safe-change pipeline for BIRD 2 eBGP, Routinator RPKI SLURM filtering, WireGuard underlay tunnels, `nftables` dead-man's rollback, and shared 1 GB RAM host telemetry on Ubuntu 24.04 LTS.

## Operational Failure Modes Prevented

| Failure Mode | Trigger | Guardrail in This Repo | Verification Drill |
| :--- | :--- | :--- | :--- |
| Firewall lockout on SSH TCP 22 | Faulty `nftables` reload drops operator IP | `scripts/nft-apply.sh` arms `systemd-run --on-active=3min` and demands a fresh external SSH handshake | `drills/01-safe-rollback.sh` |
| Syntax-broken BGP reload crashes daemon | Unchecked `bird.conf` pushed over SSH | `scripts/bird-apply.sh` ensures `bird:bird` log ownership, runs `bird -p -c`, then `birdc configure timeout 60` / `undo` | `drills/01-safe-rollback.sh` |
| Origin ASN hijack accepted | Rogue peer announces `203.0.113.0/24` as AS `65103` | `ebgp_import` rejects `ROA_INVALID` from `rpki4` before setting `bgp_local_pref` | `drills/02-rpki-origin-hijack.sh` |
| Subprefix more-specific hijack | Peer announces `203.0.113.0/25` under valid AS `65101` | RFC 8416 SLURM pins `maxPrefixLength: 24`; `roa_check` rejects `/25` as `ROA_INVALID` | `drills/03-rpki-subprefix-hijack.sh` |
| Abrupt drain drops in-flight flows | Peer withdrawn without traffic drain | `DRAIN_MODE=1` emits RFC 8326 `(65535, 0)`; receiver sets `bgp_local_pref = 0` | `drills/04-graceful-drain-wg-isolation.sh` |
| Silent WireGuard kernel route hijack | `AllowedIPs = 0.0.0.0/0` inserts default route | Every tunnel template sets `Table = off` so BIRD owns kernel route installation | `drills/04-graceful-drain-wg-isolation.sh` |
| BFD UDP 3784 bind collision or OOM | `bird` and `frr bfdd` run together on 1 GB RAM | `baseline/stack-toggle.sh` enforces single BFD owner; `zram` + swap + unit `MemoryMax` keep RSS < 460 MiB | `baseline/setup-memory-guard.sh` |

## Topology and Addressing

```text
                    +--------------------------------------+
                    |      vps1-hub (AS 65101)             |
                    |  Announces: 203.0.113.0/24           |
                    |  wg-mgmt:   10.200.0.1/24 (UDP 51819)|
                    |  Services:  BIRD + Routinator (3323) |
                    |             VictoriaMetrics (8428)   |
                    +---------+------------------+---------+
                              |                  |
          wg-edge-a           |                  | wg-edge-b
          10.200.1.1/30       |                  | 10.200.1.5/30
          (UDP 51820)         |                  | (UDP 51821)
                              |                  |
          10.200.1.2/30       |                  | 10.200.1.6/30
   +--------------------------+--+            +--+--------------------------+
   | vps2-edge-a (AS 65102)      | wg-a-b     | vps3-edge-b (AS 65103)      |
   | Announces: 198.51.100.0/24  +------------+ Hijack drill originator     |
   | wg-mgmt:   10.200.0.2/24    | .9 <-> .10 | wg-mgmt:   10.200.0.3/24    |
   | Services:  BIRD + vmagent   | (UDP 51822)| Services:  BIRD + vmagent   |
   +-----------------------------+            +-----------------------------+
```

- All WireGuard interfaces use `Table = off` and `MTU = 1420`.
- `wg-mgmt` stays active across `baseline/stack-toggle.sh` transitions so `vmagent` remote-writes to `10.200.0.1:8428` never drop.

## 1 GB RAM Host Baseline Budget

| Component | `vps1-hub` | `vps2-edge-a` | `vps3-edge-b` | Systemd `MemoryHigh` / `MemoryMax` |
| :--- | :---: | :---: | :---: | :--- |
| Kernel, `systemd`, `sshd`, `journald` | 105 MiB | 105 MiB | 105 MiB | `sshd` `OOMScoreAdjust=-900` |
| VictoriaMetrics `v1.157.0` / `vmagent` | 96 MiB | 28 MiB | 28 MiB | `144M` / `192M` (`vmagent`: `48M` / `64M`) |
| `node_exporter` `v1.13.1` | 16 MiB | 16 MiB | 16 MiB | `24M` / `32M` |
| Routinator `0.16.x` | 58 MiB | 0 MiB | 0 MiB | `64M` / `96M` |
| BIRD 2 | 18 MiB | 18 MiB | 18 MiB | `48M` / `64M` |
| Planned Repo 2 + Repo 3 coexistence | 156 MiB | 194 MiB | 250 MiB | Enforced in companion repos |
| Total Coexistence Steady-State | 449 MiB | 361 MiB | 417 MiB | Under 460 MiB (<45% of 1024 MiB) |

## Makefile Targets

```bash
make check   # Run static linters, LF check, slurm.json validation (and bird -p / nft -c -f on Linux)
sudo make lab NODE=vps1-hub   # Apply memory guardrails and install BGP/RPKI stack on Ubuntu 24.04
sudo make drill  # Execute all 4 isolated ip netns fault drills on Ubuntu 24.04
make clean   # Remove transient local logs and temporary artifacts
```

## Verification Status

- Local Windows host checks: `shellcheck -S warning`, `shfmt -d -i 2`, `yamllint -d relaxed`, Python RFC 8416 `slurm.json` validation, LF byte verification, and `make check` static targets run locally.
- Ubuntu 24.04 runtime checks (`bird -p -c`, `nft -c -f`, and the 4 `ip netns` drills in `drills/`) require Linux kernel namespaces and are verified in `.github/workflows/ci.yml` on `ubuntu-24.04` (or a local Ubuntu 24.04 VM).

## Repository Layout

- `baseline/`: `setup-memory-guard.sh`, `stack-toggle.sh`, `install-telemetry.sh`, Prometheus scrape configs, sysctls
- `topology/`: `inventory.yml`
- `configs/`: WireGuard `.conf.tmpl`, BIRD 2 configs, Routinator `slurm.json`, `nftables` rulesets
- `scripts/`: `render-wg.sh`, `bird-apply.sh`, `nft-apply.sh`, `install-bgp-rpki.sh`
- `drills/`: 4 isolated `ip netns` verification scripts and `lib.sh`
- `systemd/`: Hardened service units and `bird.service.d/hardening.conf`
- `docs/`: ADRs and operator cutover runbook

What Broke During Bring-Up
BIRD community tuple matching: The RFC 8326 graceful-drain drill initially failed to match (65535, 0) because of BIRD's bgp_community output format; updated the drill parser to match BIRD's exact tuple syntax.

Safety choice: Paired nft -c -f validation with a systemd-run rollback timer so a bad firewall change self-recovers instead of locking out SSH.
