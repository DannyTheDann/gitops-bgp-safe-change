#!/usr/bin/env bash
set -euo pipefail

# Drill 03: vps3 announces 203.0.113.0/25 with origin AS 65101; validating peer
# rejects /25 as ROA_INVALID because SLURM pins maxPrefixLength: 24 while accepting /24.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=drills/lib.sh
source "${SCRIPT_DIR}/lib.sh"

register_cleanup
require_drill_deps ip bird birdc routinator curl

NS2="sub-vps2-$$"
NS3="sub-vps3-$$"
create_ns "$NS2"
create_ns "$NS3"
connect_ns_veth "$NS2" "veth-2b" "10.200.1.9/30" "$NS3" "veth-3a" "10.200.1.10/30"

start_routinator_ns "$NS2" 3323 8323

BIRD2="${WORK_DIR}/vps2.conf"
BIRD3="${WORK_DIR}/vps3.conf"
CTL2="${WORK_DIR}/vps2.ctl"
LOG2="${WORK_DIR}/vps2-bird.log"
LOG3="${WORK_DIR}/vps3-bird.log"
touch "$LOG2" "$LOG3"

cat <<EOF >"$BIRD2"
log "${LOG2}" all;
router id 10.200.0.2;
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
  bgp_local_pref = 100;
  accept;
}

protocol bgp edge_b {
  local 10.200.1.9 as 65102;
  neighbor 10.200.1.10 as 65103;
  strict bind yes;
  ipv4 {
    import filter ebgp_import;
    export none;
  };
}
EOF

# Prepend AS 65101 so origin matches SLURM ASN and rejection isolates maxPrefixLength: 24.
cat <<EOF >"$BIRD3"
log "${LOG3}" all;
router id 10.200.0.3;
protocol device { scan time 5; }
protocol kernel { ipv4 { import none; export none; }; }

protocol static subprefix_orig {
  ipv4;
  route 203.0.113.0/24 blackhole;
  route 203.0.113.0/25 blackhole;
}

protocol bgp edge_a {
  local 10.200.1.10 as 65103;
  neighbor 10.200.1.9 as 65102;
  strict bind yes;
  ipv4 {
    import none;
    export filter {
      if source = RTS_STATIC then {
        bgp_path.prepend(65101);
        accept;
      }
      reject;
    };
  };
}
EOF

start_bird_ns "$NS2" "vps2" "$BIRD2"
wait_rpki_populated "$NS2" "$CTL2" "203.0.113.0/24"

start_bird_ns "$NS3" "vps3" "$BIRD3"
wait_bgp_established "$NS2" "$CTL2" "edge_b"

sleep 1

if ip netns exec "$NS2" birdc -s "$CTL2" show route table master4 | grep -qF "203.0.113.0/25"; then
  echo "FAIL: subprefix 203.0.113.0/25 exceeded maxPrefixLength 24 and was accepted" >&2
  exit 1
fi

if ! grep -q "RPKI reject: 203.0.113.0/25 origin 65101" "$LOG2"; then
  echo "FAIL: missing RPKI reject log entry for 203.0.113.0/25 origin 65101" >&2
  exit 1
fi

if ! ip netns exec "$NS2" birdc -s "$CTL2" show route table master4 | grep -qF "203.0.113.0/24"; then
  echo "FAIL: valid ROA route 203.0.113.0/24 origin 65101 was not accepted" >&2
  exit 1
fi

echo "PASS: subprefix 203.0.113.0/25 rejected for exceeding maxPrefixLength: 24"
print_diagnostic_views "$NS2" "$CTL2" "$LOG2" 8323
