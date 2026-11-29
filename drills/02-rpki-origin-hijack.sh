#!/usr/bin/env bash
set -euo pipefail

# Drill 02: vps3 (AS 65103) announces 203.0.113.0/24; vps1 (AS 65101) rejects it
# as ROA_INVALID using Routinator SLURM ROAs while accepting valid/unknown controls.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=drills/lib.sh
source "${SCRIPT_DIR}/lib.sh"

register_cleanup
require_drill_deps ip bird birdc routinator curl

NS1="rpki-vps1-$$"
NS3="rpki-vps3-$$"
create_ns "$NS1"
create_ns "$NS3"
connect_ns_veth "$NS1" "veth-1b" "10.200.1.5/30" "$NS3" "veth-3b" "10.200.1.6/30"

start_routinator_ns "$NS1" 3323 8323

BIRD1="${WORK_DIR}/vps1.conf"
BIRD3="${WORK_DIR}/vps3.conf"
CTL1="${WORK_DIR}/vps1.ctl"
LOG1="${WORK_DIR}/vps1-bird.log"
LOG3="${WORK_DIR}/vps3-bird.log"
touch "$LOG1" "$LOG3"

cat <<EOF >"$BIRD1"
log "${LOG1}" all;
router id 10.200.0.1;
roa4 table rpki4;

protocol rpki rpki_local {
  roa4 { table rpki4; };
  remote 127.0.0.1 port 3323;
  retry keep 90;
  refresh keep 900;
  expire keep 172800;
}

protocol device { scan time 5; }
protocol kernel { ipv4 { import none; export all; }; }

filter ebgp_import {
  if roa_check(rpki4, net, bgp_path.last_nonaggregated) = ROA_INVALID then {
    print "RPKI reject: ", net, " origin ", bgp_path.last_nonaggregated;
    reject;
  }
  if (65535, 0) ~ bgp_community then {
    bgp_local_pref = 0;
    accept;
  }
  bgp_local_pref = 100;
  accept;
}

protocol bgp edge_b {
  local 10.200.1.5 as 65101;
  neighbor 10.200.1.6 as 65103;
  strict bind yes;
  ipv4 {
    import filter ebgp_import;
    export none;
  };
}
EOF

cat <<EOF >"$BIRD3"
log "${LOG3}" all;
router id 10.200.0.3;
protocol device { scan time 5; }
protocol kernel { ipv4 { import none; export none; }; }

protocol static hijack_orig {
  ipv4;
  route 203.0.113.0/24 blackhole;
  route 192.0.2.0/24 blackhole;
}

protocol bgp hub {
  local 10.200.1.6 as 65103;
  neighbor 10.200.1.5 as 65101;
  strict bind yes;
  ipv4 {
    import none;
    export where source = RTS_STATIC;
  };
}
EOF

start_bird_ns "$NS1" "vps1" "$BIRD1"
wait_rpki_populated "$NS1" "$CTL1" "203.0.113.0/24"

start_bird_ns "$NS3" "vps3" "$BIRD3"
wait_bgp_established "$NS1" "$CTL1" "edge_b"

sleep 1

if ip netns exec "$NS1" birdc -s "$CTL1" show route table master4 | grep -qF "203.0.113.0/24"; then
  echo "FAIL: hijacked 203.0.113.0/24 from AS 65103 entered $NS1 route table" >&2
  exit 1
fi

if ! grep -q "RPKI reject: 203.0.113.0/24 origin 65103" "$LOG1"; then
  echo "FAIL: missing RPKI reject log entry for 203.0.113.0/24 origin 65103" >&2
  exit 1
fi

if ! ip netns exec "$NS1" birdc -s "$CTL1" show route table master4 | grep -qF "192.0.2.0/24"; then
  echo "FAIL: control prefix 192.0.2.0/24 was not accepted over BGP" >&2
  exit 1
fi

echo "PASS: AS 65103 origin hijack 203.0.113.0/24 rejected as ROA_INVALID"
print_diagnostic_views "$NS1" "$CTL1" "$LOG1" 8323
