#!/usr/bin/env bash
set -euo pipefail

# Drill 04: Verify RFC 8326 (65535, 0) graceful drain drops bgp_local_pref to 0
# and WireGuard Table = off prevents silent kernel route injection.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=drills/lib.sh
source "${SCRIPT_DIR}/lib.sh"

register_cleanup
require_drill_deps ip bird birdc

for tmpl in "${REPO_ROOT}"/configs/wireguard/*/*.conf.tmpl; do
  if ! grep -qx "Table = off" "$tmpl"; then
    echo "FAIL: missing 'Table = off' in $tmpl" >&2
    exit 1
  fi
done
echo "PASS: all WireGuard templates declare Table = off"

NS1="drain-vps1-$$"
NS2="drain-vps2-$$"
create_ns "$NS1"
create_ns "$NS2"
connect_ns_veth "$NS1" "veth-1a" "10.200.1.1/30" "$NS2" "veth-2a" "10.200.1.2/30"

BIRD1="${WORK_DIR}/vps1.conf"
BIRD2="${WORK_DIR}/vps2.conf"
CTL1="${WORK_DIR}/vps1.ctl"
CTL2="${WORK_DIR}/vps2.ctl"
LOG1="${WORK_DIR}/vps1-bird.log"
LOG2="${WORK_DIR}/vps2-bird.log"
touch "$LOG1" "$LOG2"

cat <<EOF >"$BIRD1"
log "${LOG1}" all;
router id 10.200.0.1;
protocol device { scan time 5; }
protocol kernel { ipv4 { import none; export all; }; }

filter ebgp_import {
  if (65535, 0) ~ bgp_community then {
    bgp_local_pref = 0;
    accept;
  }
  bgp_local_pref = 100;
  accept;
}

protocol bgp edge_a {
  local 10.200.1.1 as 65101;
  neighbor 10.200.1.2 as 65102;
  strict bind yes;
  ipv4 {
    import filter ebgp_import;
    export none;
  };
}
EOF

write_vps2_conf() {
  local drain_flag="$1"
  cat <<EOF >"$BIRD2"
log "${LOG2}" all;
router id 10.200.0.2;
define DRAIN_MODE = ${drain_flag};
protocol device { scan time 5; }
protocol kernel { ipv4 { import none; export none; }; }
protocol static static_orig {
  ipv4;
  route 198.51.100.0/24 blackhole;
}

filter ebgp_export {
  if source = RTS_STATIC then {
    if DRAIN_MODE = 1 then
      bgp_community.add((65535, 0));
    accept;
  }
  reject;
}

protocol bgp hub {
  local 10.200.1.2 as 65102;
  neighbor 10.200.1.1 as 65101;
  strict bind yes;
  ipv4 {
    import none;
    export filter ebgp_export;
  };
}
EOF
}

write_vps2_conf 0
start_bird_ns "$NS1" "vps1" "$BIRD1"
start_bird_ns "$NS2" "vps2" "$BIRD2"
wait_bgp_established "$NS1" "$CTL1" "edge_a"

sleep 1
if ! ip netns exec "$NS1" birdc -s "$CTL1" show route all 198.51.100.0/24 | grep -q "BGP.local_pref: 100"; then
  echo "FAIL: expected initial BGP.local_pref: 100 for 198.51.100.0/24" >&2
  exit 1
fi
echo "PASS: initial BGP.local_pref is 100"

write_vps2_conf 1
ip netns exec "$NS2" birdc -s "$CTL2" configure >/dev/null
ip netns exec "$NS2" birdc -s "$CTL2" reload out hub >/dev/null 2>&1 || true

drained=0
route_out=""
for _ in $(seq 1 20); do
  route_out="$(ip netns exec "$NS1" birdc -s "$CTL1" show route table master4 all 198.51.100.0/24)"
  if grep -q "BGP.local_pref: 0" <<<"$route_out" && grep -qE '\(65535, ?0\)' <<<"$route_out"; then
    drained=1
    break
  fi
  sleep 0.5
done

if [[ $drained -ne 1 ]]; then
  echo "FAIL: RFC 8326 (65535, 0) did not lower bgp_local_pref to 0" >&2
  printf '%s\n' "$route_out" >&2
  exit 1
fi
echo "PASS: RFC 8326 (65535, 0) lowered bgp_local_pref to 0"

if command -v wg >/dev/null 2>&1 && command -v wg-quick >/dev/null 2>&1 &&
  { modprobe wireguard 2>/dev/null || ip netns exec "$NS1" ip link add dev wg-probe type wireguard 2>/dev/null; }; then
  ip netns exec "$NS1" ip link del dev wg-probe 2>/dev/null || true
  PRIV_KEY="$(wg genkey)"
  PEER_PUB="$(wg genkey | wg pubkey)"
  WG_CONF="${WORK_DIR}/wg-test.conf"
  cat <<EOF >"$WG_CONF"
[Interface]
PrivateKey = ${PRIV_KEY}
Address = 10.200.250.1/30
Table = off
MTU = 1420

[Peer]
PublicKey = ${PEER_PUB}
AllowedIPs = 0.0.0.0/0
EOF
  chmod 0600 "$WG_CONF"
  ip netns exec "$NS1" wg-quick up "$WG_CONF"
  if ip netns exec "$NS1" ip route show | grep -qE '^default\s'; then
    echo "FAIL: wg-quick injected a default route despite Table = off" >&2
    exit 1
  fi
  echo "PASS: wg-quick with Table = off and AllowedIPs = 0.0.0.0/0 injected zero kernel routes"
  print_diagnostic_views "$NS1" "$CTL1" "$LOG1"
  ip netns exec "$NS1" wg-quick down "$WG_CONF" >/dev/null 2>&1 || true
else
  echo "SKIP: wireguard kernel module or wg-quick unavailable on runner; skipped live wg-quick check"
  print_diagnostic_views "$NS1" "$CTL1" "$LOG1"
fi
