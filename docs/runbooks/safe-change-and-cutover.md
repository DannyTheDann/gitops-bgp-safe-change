# Runbook: Safe BGP and nftables Change Application

## 1. Safe BIRD Configuration Change

Validate and apply candidate configs with automatic rollback if protocol or RPKI checks fail:

```bash
sudo ./scripts/bird-apply.sh configs/bird/vps1-hub.conf
```

The script creates `/var/log/bird/bird.log` as `bird:bird` before `bird -p -c`, loads via `birdc configure timeout 60`, checks `birdc show protocols`, and issues `birdc configure confirm` or `birdc configure undo`.

## 2. Safe nftables Ruleset Cutover

Run from the operator workstation against the VPS public IP or SSH alias (never `localhost`):

```bash
./scripts/nft-apply.sh --remote vps1-hub configs/nftables/vps1-hub.nft
```

If applying directly on the VPS without `--remote`, leave `nft-rollback.timer` armed and run the external second handshake from your workstation:

```bash
ssh -o BatchMode=yes -o ConnectTimeout=5 -o ControlMaster=no vps1-hub 'sudo systemctl stop nft-rollback.timer'
```

## 3. Stack Switching and BFD Ownership

Check active units and UDP 3784 ownership:

```bash
./baseline/stack-toggle.sh status
```

Switch into isolated BGP drill mode or full coexistence mode:

```bash
sudo ./baseline/stack-toggle.sh bgp
sudo ./baseline/stack-toggle.sh all
```

## 4. Three Diagnostic Views

1. Control plane: `sudo birdc show protocols all`, `sudo birdc show route all`, `sudo birdc show route table rpki4`
2. Kernel and firewall: `ip route show`, `sudo wg show`, `sudo nft -a list ruleset`
3. Telemetry and logs: `curl -s 127.0.0.1:8323/metrics`, `sudo journalctl -u bird -u routinator -n 50`
