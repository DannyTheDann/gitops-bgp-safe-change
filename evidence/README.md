# Verification Evidence

Populate this directory with live captures from Ubuntu 24.04 CI or Gate 3 VPS cutover:

- `ci-drill-summary.txt`: output from `sudo make drill` on Ubuntu 24.04
- `bird-protocols.txt`: `birdc show protocols all` and `birdc show route all` from `vps1-hub`
- `rpki-roas.txt`: `birdc show route table rpki4` and `curl -s 127.0.0.1:8323/metrics`
- `nft-ruleset.txt`: `nft -a list ruleset` and `wg show`
- `memory-footprint.txt`: `free -m`, `swapon --show`, and RSS breakdown across active units
