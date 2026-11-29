#!/usr/bin/env bash
set -euo pipefail

# Drill 01: Verify bird -p rejects syntax errors and nftables dead-man's rollback
# automatically restores connectivity when an external probe fails.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=drills/lib.sh
source "${SCRIPT_DIR}/lib.sh"

register_cleanup
require_drill_deps ip bird birdc nft ping

BAD_BIRD="${WORK_DIR}/bad-bird.conf"
cat <<'EOF' >"$BAD_BIRD"
router id invalid-token-here;
EOF

if bird -p -c "$BAD_BIRD" >/dev/null 2>&1; then
  echo "FAIL: bird -p accepted syntax-broken config" >&2
  exit 1
fi
echo "PASS: bird -p rejected syntax-broken config"

NS1="rb-vps1-$$"
NS2="rb-vps2-$$"
create_ns "$NS1"
create_ns "$NS2"
connect_ns_veth "$NS1" "veth-1a" "10.200.1.1/30" "$NS2" "veth-2a" "10.200.1.2/30"

BIRD1="${WORK_DIR}/vps1.conf"
BIRD2="${WORK_DIR}/vps2.conf"
CTL1="${WORK_DIR}/vps1.ctl"
LOG1="${WORK_DIR}/vps1-bird.log"
LOG2="${WORK_DIR}/vps2-bird.log"
touch "$LOG1" "$LOG2"

cat <<EOF >"$BIRD1"
log "${LOG1}" all;
router id 10.200.0.1;
protocol device { scan time 5; }
protocol kernel { ipv4 { import none; export all; }; }
protocol static { ipv4; route 203.0.113.0/24 blackhole; }
protocol bgp peer2 {
  local 10.200.1.1 as 65101;
  neighbor 10.200.1.2 as 65102;
  strict bind yes;
  ipv4 { import all; export all; };
}
EOF

cat <<EOF >"$BIRD2"
log "${LOG2}" all;
router id 10.200.0.2;
protocol device { scan time 5; }
protocol kernel { ipv4 { import none; export all; }; }
protocol bgp peer1 {
  local 10.200.1.2 as 65102;
  neighbor 10.200.1.1 as 65101;
  strict bind yes;
  ipv4 { import all; export all; };
}
EOF

start_bird_ns "$NS1" "vps1" "$BIRD1"
start_bird_ns "$NS2" "vps2" "$BIRD2"
wait_bgp_established "$NS1" "$CTL1" "peer2"

GOOD_NFT="${WORK_DIR}/good.nft"
BAD_NFT="${WORK_DIR}/bad.nft"
BACKUP_NFT="${WORK_DIR}/nft-backup.nft"

cat <<'EOF' >"$GOOD_NFT"
table inet filter
flush table inet filter

table inet filter {
  chain input {
    type filter hook input priority filter; policy drop;
    iifname "lo" accept
    ct state established,related accept
    ip protocol icmp icmp type echo-request accept
    iifname "veth-1a" tcp dport 179 accept
  }
  chain forward {
    type filter hook forward priority filter; policy drop;
    tcp flags & (syn | rst) == syn tcp option maxseg size set rt mtu
  }
  chain output {
    type filter hook output priority filter; policy accept;
  }
}
EOF

cat <<'EOF' >"$BAD_NFT"
table inet filter
flush table inet filter

table inet filter {
  chain input {
    type filter hook input priority filter; policy drop;
    iifname "lo" accept
    iifname "veth-1a" ip saddr 10.200.1.2 drop
  }
  chain forward {
    type filter hook forward priority filter; policy drop;
  }
  chain output {
    type filter hook output priority filter; policy accept;
  }
}
EOF

ip netns exec "$NS1" nft -c -f "$GOOD_NFT"
ip netns exec "$NS1" nft -f "$GOOD_NFT"
ip netns exec "$NS2" ping -c 1 -W 1 10.200.1.1 >/dev/null
{
  printf 'flush ruleset\n'
  ip netns exec "$NS1" nft list ruleset
} >"$BACKUP_NFT"

# Arm 5s rollback timer inside drill (mirrors 3min production systemd-run timer).
if [[ -d /run/systemd/system ]] && command -v systemd-run >/dev/null 2>&1; then
  systemd-run --unit="nft-drill-rb-$$" --on-active=5s \
    --timer-property=AccuracySec=100ms \
    /usr/sbin/ip netns exec "$NS1" /usr/sbin/nft -f "$BACKUP_NFT" >/dev/null
else
  (
    sleep 5
    if ip netns list | awk '{print $1}' | grep -qx "$NS1"; then
      ip netns exec "$NS1" nft -f "$BACKUP_NFT" || true
    fi
  ) &
  TRACKED_PIDS+=("$!")
fi

ip netns exec "$NS1" nft -f "$BAD_NFT"

if ip netns exec "$NS2" ping -c 1 -W 1 10.200.1.1 >/dev/null 2>&1; then
  echo "FAIL: external probe still reached $NS1 after locking ruleset" >&2
  exit 1
fi
echo "PASS: faulty ruleset blocked external probe from $NS2"

recovered=0
for _ in $(seq 1 15); do
  if ip netns exec "$NS2" ping -c 1 -W 1 10.200.1.1 >/dev/null 2>&1; then
    recovered=1
    break
  fi
  sleep 1
done

if [[ $recovered -ne 1 ]]; then
  echo "FAIL: dead-man's rollback did not restore $NS1 connectivity" >&2
  exit 1
fi
echo "PASS: dead-man's rollback restored $NS1 connectivity automatically"

print_diagnostic_views "$NS1" "$CTL1" "$LOG1"
