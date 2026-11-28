#!/usr/bin/env bash
set -euo pipefail

# Switch active lab stacks while keeping wg-mgmt, telemetry, and sshd running.
# Enforces mutually exclusive BFD UDP 3784 ownership between bird and frr bfdd.

FRR_DAEMONS="/etc/frr/daemons"
PERSISTENT_UNITS=(
  "wg-quick@wg-mgmt.service"
  "node_exporter.service"
  "victoriametrics.service"
  "vmagent.service"
  "ssh.service"
)
BGP_UNITS=("bird.service" "routinator.service")
VRF_UNITS=("frr.service" "strongswan.service")
ZTNA_UNITS=("spire-server.service" "spire-agent.service" "envoy.service")

usage() {
  cat <<'EOF' >&2
Usage: stack-toggle.sh <all|bgp|vrf-ipsec|ztna|status>
EOF
  exit 2
}

unit_exists() {
  local unit="$1"
  systemctl list-unit-files "$unit" --no-legend 2>/dev/null | awk '{print $1}' | grep -qx "$unit"
}

stop_units() {
  local unit
  for unit in "$@"; do
    if unit_exists "$unit" && systemctl is-active --quiet "$unit"; then
      systemctl stop "$unit"
    fi
  done
}

start_units() {
  local unit
  for unit in "$@"; do
    if unit_exists "$unit"; then
      systemctl start "$unit"
    fi
  done
}

set_frr_bfdd() {
  local target="$1"
  if [[ -f $FRR_DAEMONS ]]; then
    if grep -qE '^bfdd=' "$FRR_DAEMONS"; then
      sed -i "s/^bfdd=.*/bfdd=${target}/" "$FRR_DAEMONS"
    else
      printf 'bfdd=%s\n' "$target" >>"$FRR_DAEMONS"
    fi
  fi
}

ensure_persistent_up() {
  local unit
  for unit in "${PERSISTENT_UNITS[@]}"; do
    if unit_exists "$unit" && ! systemctl is-active --quiet "$unit"; then
      systemctl start "$unit"
    fi
  done
}

show_status() {
  local unit state
  echo "Persistent units:"
  for unit in "${PERSISTENT_UNITS[@]}"; do
    if unit_exists "$unit"; then
      state="$(systemctl is-active "$unit" || true)"
      printf '  %-28s %s\n' "$unit" "$state"
    fi
  done

  echo "Stack units:"
  for unit in "${BGP_UNITS[@]}" "${VRF_UNITS[@]}" "${ZTNA_UNITS[@]}"; do
    if unit_exists "$unit"; then
      state="$(systemctl is-active "$unit" || true)"
      printf '  %-28s %s\n' "$unit" "$state"
    fi
  done

  if [[ -f $FRR_DAEMONS ]]; then
    echo "FRR bfdd setting: $(grep -E '^bfdd=' "$FRR_DAEMONS" || echo 'unset')"
  fi

  if command -v ss >/dev/null 2>&1; then
    echo "UDP 3784 BFD socket owner:"
    ss -ulnp 'sport = :3784' || true
  fi
}

main() {
  if [[ $# -ne 1 ]]; then
    usage
  fi

  local mode="$1"
  if [[ $mode == "status" ]]; then
    show_status
    return 0
  fi

  if [[ $EUID -ne 0 ]]; then
    echo "stack-toggle.sh $mode must run as root" >&2
    exit 1
  fi

  ensure_persistent_up

  case "$mode" in
  bgp)
    stop_units "${VRF_UNITS[@]}" "${ZTNA_UNITS[@]}"
    set_frr_bfdd "no"
    start_units "${BGP_UNITS[@]}"
    ;;
  vrf-ipsec)
    stop_units "${BGP_UNITS[@]}" "${ZTNA_UNITS[@]}"
    set_frr_bfdd "yes"
    start_units "${VRF_UNITS[@]}"
    ;;
  ztna)
    stop_units "${BGP_UNITS[@]}" "${VRF_UNITS[@]}"
    start_units "${ZTNA_UNITS[@]}"
    ;;
  all)
    # Coexistence mode leaves BFD UDP 3784 with bird so frr bfdd does not collide.
    if unit_exists "frr.service" && systemctl is-active --quiet "frr.service"; then
      systemctl stop "frr.service"
    fi
    set_frr_bfdd "no"
    start_units "${BGP_UNITS[@]}" "${VRF_UNITS[@]}" "${ZTNA_UNITS[@]}"
    ;;
  *)
    usage
    ;;
  esac

  show_status
}

main "$@"
