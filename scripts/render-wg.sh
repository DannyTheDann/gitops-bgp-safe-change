#!/usr/bin/env bash
set -euo pipefail

# Generate per-interface WireGuard keys if missing and render templates to /etc/wireguard.

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
NODE=""
PEERS_ENV=""
OUT_DIR="/etc/wireguard"

usage() {
  cat <<'EOF' >&2
Usage: render-wg.sh --node <vps1-hub|vps2-edge-a|vps3-edge-b> --peers-env <file> [--out-dir /etc/wireguard]
EOF
  exit 2
}

while [[ $# -gt 0 ]]; do
  case "$1" in
  --node)
    [[ $# -ge 2 ]] || usage
    NODE="$2"
    shift 2
    ;;
  --peers-env)
    [[ $# -ge 2 ]] || usage
    PEERS_ENV="$2"
    shift 2
    ;;
  --out-dir)
    [[ $# -ge 2 ]] || usage
    OUT_DIR="$2"
    shift 2
    ;;
  *)
    usage
    ;;
  esac
done

case "$NODE" in
vps1-hub | vps2-edge-a | vps3-edge-b) ;;
*) usage ;;
esac

if [[ -z $PEERS_ENV || ! -f $PEERS_ENV ]]; then
  echo "Missing peers env file: $PEERS_ENV" >&2
  exit 1
fi

# shellcheck source=/dev/null
source "$PEERS_ENV"

install -d -m 0700 "$OUT_DIR"
TMPL_DIR="${REPO_ROOT}/configs/wireguard/${NODE}"

for tmpl in "${TMPL_DIR}"/*.conf.tmpl; do
  iface="$(basename "$tmpl" .conf.tmpl)"
  key_file="${OUT_DIR}/${iface}.key"
  pub_file="${OUT_DIR}/${iface}.pub"
  out_conf="${OUT_DIR}/${iface}.conf"

  if [[ ! -f $key_file ]]; then
    umask 077
    wg genkey | tee "$key_file" | wg pubkey >"$pub_file"
    chmod 0600 "$key_file"
    chmod 0644 "$pub_file"
  fi

  sed \
    -e "s|@VPS1_PUBLIC_IP@|${VPS1_PUBLIC_IP:?missing VPS1_PUBLIC_IP}|g" \
    -e "s|@VPS2_PUBLIC_IP@|${VPS2_PUBLIC_IP:?missing VPS2_PUBLIC_IP}|g" \
    -e "s|@VPS3_PUBLIC_IP@|${VPS3_PUBLIC_IP:?missing VPS3_PUBLIC_IP}|g" \
    -e "s|@VPS1_WG_MGMT_PUBKEY@|${VPS1_WG_MGMT_PUBKEY:?missing VPS1_WG_MGMT_PUBKEY}|g" \
    -e "s|@VPS2_WG_MGMT_PUBKEY@|${VPS2_WG_MGMT_PUBKEY:?missing VPS2_WG_MGMT_PUBKEY}|g" \
    -e "s|@VPS3_WG_MGMT_PUBKEY@|${VPS3_WG_MGMT_PUBKEY:?missing VPS3_WG_MGMT_PUBKEY}|g" \
    -e "s|@VPS1_WG_EDGE_A_PUBKEY@|${VPS1_WG_EDGE_A_PUBKEY:-}|g" \
    -e "s|@VPS2_WG_EDGE_A_PUBKEY@|${VPS2_WG_EDGE_A_PUBKEY:-}|g" \
    -e "s|@VPS1_WG_EDGE_B_PUBKEY@|${VPS1_WG_EDGE_B_PUBKEY:-}|g" \
    -e "s|@VPS3_WG_EDGE_B_PUBKEY@|${VPS3_WG_EDGE_B_PUBKEY:-}|g" \
    -e "s|@VPS2_WG_A_B_PUBKEY@|${VPS2_WG_A_B_PUBKEY:-}|g" \
    -e "s|@VPS3_WG_A_B_PUBKEY@|${VPS3_WG_A_B_PUBKEY:-}|g" \
    "$tmpl" >"$out_conf"
  chmod 0600 "$out_conf"
done
