#!/usr/bin/env bash
set -euo pipefail

# Shared helpers for isolated ip netns BGP/RPKI/nftables fault drills.

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK_DIR="$(mktemp -d /tmp/bgp-drill.XXXXXX)"
CREATED_NS=()
TRACKED_PIDS=()

cleanup_drill() {
  local pid ns
  for pid in "${TRACKED_PIDS[@]:-}"; do
    if [[ -n $pid ]] && kill -0 "$pid" 2>/dev/null; then
      kill "$pid" 2>/dev/null || true
      wait "$pid" 2>/dev/null || true
    fi
  done
  for ns in "${CREATED_NS[@]:-}"; do
    if [[ -n $ns ]] && ip netns list | awk '{print $1}' | grep -qx "$ns"; then
      ip netns del "$ns" 2>/dev/null || true
    fi
  done
  rm -rf "$WORK_DIR"
}

register_cleanup() {
  trap cleanup_drill EXIT
}

require_drill_deps() {
  if [[ "$(uname -s)" != "Linux" ]]; then
    echo "ip netns drills require Linux (Ubuntu 24.04)" >&2
    exit 1
  fi
  if [[ $EUID -ne 0 ]]; then
    echo "ip netns drills must run as root" >&2
    exit 1
  fi
  local bin
  for bin in "$@"; do
    if ! command -v "$bin" >/dev/null 2>&1; then
      echo "Missing required tool: $bin" >&2
      exit 1
    fi
  done
}

create_ns() {
  local ns="$1"
  ip netns add "$ns"
  CREATED_NS+=("$ns")
  ip netns exec "$ns" ip link set lo up
}

connect_ns_veth() {
  local ns_a="$1"
  local if_a="$2"
  local cidr_a="$3"
  local ns_b="$4"
  local if_b="$5"
  local cidr_b="$6"

  ip link add "$if_a" type veth peer name "$if_b"
  ip link set "$if_a" netns "$ns_a"
  ip link set "$if_b" netns "$ns_b"
  ip netns exec "$ns_a" ip addr add "$cidr_a" dev "$if_a"
  ip netns exec "$ns_a" ip link set "$if_a" up
  ip netns exec "$ns_b" ip addr add "$cidr_b" dev "$if_b"
  ip netns exec "$ns_b" ip link set "$if_b" up
}

start_routinator_ns() {
  local ns="$1"
  local rtr_port="$2"
  local http_port="$3"
  local base_dir="${WORK_DIR}/rtr-${ns}"
  local log_file="${WORK_DIR}/routinator-${ns}.log"

  mkdir -p "${base_dir}/repository"
  ip netns exec "$ns" routinator \
    --repository-dir "$base_dir" \
    --no-rir-tals \
    --exceptions="${REPO_ROOT}/configs/routinator/slurm.json" \
    server \
    --rtr "127.0.0.1:${rtr_port}" \
    --http "127.0.0.1:${http_port}" >"$log_file" 2>&1 &
  TRACKED_PIDS+=("$!")

  for _ in $(seq 1 30); do
    if ip netns exec "$ns" curl -fsS "http://127.0.0.1:${http_port}/metrics" >/dev/null 2>&1; then
      return 0
    fi
    sleep 0.5
  done

  echo "Routinator failed to start in $ns (log follows):" >&2
  cat "$log_file" >&2
  return 1
}

start_bird_ns() {
  local ns="$1"
  local name="$2"
  local conf="$3"
  local ctl="${WORK_DIR}/${name}.ctl"
  local pidfile="${WORK_DIR}/${name}.pid"

  bird -p -c "$conf"
  ip netns exec "$ns" bird -c "$conf" -s "$ctl" -P "$pidfile" -f &
  TRACKED_PIDS+=("$!")

  for _ in $(seq 1 20); do
    if ip netns exec "$ns" birdc -s "$ctl" show status >/dev/null 2>&1; then
      return 0
    fi
    sleep 0.5
  done

  echo "BIRD failed to start in $ns ($conf)" >&2
  return 1
}

wait_bgp_established() {
  local ns="$1"
  local ctl="$2"
  local proto="$3"

  for _ in $(seq 1 40); do
    if ip netns exec "$ns" birdc -s "$ctl" show protocols "$proto" | grep -q "Established"; then
      return 0
    fi
    sleep 0.5
  done

  echo "BGP session $proto in $ns did not reach Established" >&2
  ip netns exec "$ns" birdc -s "$ctl" show protocols all "$proto" >&2 || true
  return 1
}

wait_rpki_populated() {
  local ns="$1"
  local ctl="$2"
  local prefix="$3"

  for _ in $(seq 1 30); do
    if ip netns exec "$ns" birdc -s "$ctl" show route table rpki4 | grep -qF "$prefix"; then
      return 0
    fi
    sleep 0.5
  done

  echo "rpki4 table in $ns did not populate $prefix" >&2
  ip netns exec "$ns" birdc -s "$ctl" show route table rpki4 >&2 || true
  return 1
}

print_diagnostic_views() {
  local ns="$1"
  local ctl="$2"
  local bird_log="$3"
  local rtr_http_port="${4:-}"

  echo "--- [View 1: Control Plane ($ns)] ---"
  ip netns exec "$ns" birdc -s "$ctl" show protocols all || true
  ip netns exec "$ns" birdc -s "$ctl" show route table master4 all || true

  echo "--- [View 2: Kernel / Firewall ($ns)] ---"
  ip netns exec "$ns" ip route show || true
  ip netns exec "$ns" wg show 2>/dev/null || true
  ip netns exec "$ns" nft -a list ruleset 2>/dev/null || true

  echo "--- [View 3: Telemetry / Logs ($ns)] ---"
  if [[ -n $rtr_http_port ]]; then
    ip netns exec "$ns" curl -s "http://127.0.0.1:${rtr_http_port}/metrics" | head -n 20 || true
  fi
  if [[ -f $bird_log ]]; then
    tail -n 25 "$bird_log" || true
  fi
}
