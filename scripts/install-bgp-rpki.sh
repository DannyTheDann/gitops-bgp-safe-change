#!/usr/bin/env bash
set -euo pipefail

# Install BIRD 2, nftables, WireGuard tools, sysctls, and hardened systemd units.
# On vps1-hub, also configures packages.nlnetlabs.nl noble main for Routinator 0.16.x.

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
NODE=""

usage() {
  cat <<'EOF' >&2
Usage: install-bgp-rpki.sh --node <vps1-hub|vps2-edge-a|vps3-edge-b>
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
  *)
    usage
    ;;
  esac
done

case "$NODE" in
vps1-hub | vps2-edge-a | vps3-edge-b) ;;
*) usage ;;
esac

if [[ $EUID -ne 0 ]]; then
  echo "install-bgp-rpki.sh must run as root" >&2
  exit 1
fi

export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get install -y bird2 nftables wireguard-tools curl ca-certificates gnupg jq

install -m 0644 "${REPO_ROOT}/baseline/sysctl/99-bgp-wireguard.conf" \
  /etc/sysctl.d/99-bgp-wireguard.conf
sysctl -p /etc/sysctl.d/99-bgp-wireguard.conf

install -d -o bird -g bird -m 0750 /var/log/bird
if [[ ! -e /var/log/bird/bird.log ]]; then
  install -o bird -g bird -m 0640 /dev/null /var/log/bird/bird.log
fi
install -d -m 0755 /etc/systemd/system/bird.service.d
install -m 0644 "${REPO_ROOT}/systemd/bird.service.d/hardening.conf" \
  /etc/systemd/system/bird.service.d/hardening.conf

if [[ $NODE == "vps1-hub" ]]; then
  install -d -m 0755 /etc/apt/keyrings
  curl -fsSL https://packages.nlnetlabs.nl/aptkey.asc |
    gpg --dearmor --yes -o /etc/apt/keyrings/nlnetlabs-archive-keyring.gpg
  cat <<'EOF' >/etc/apt/sources.list.d/nlnetlabs.list
deb [arch=amd64 signed-by=/etc/apt/keyrings/nlnetlabs-archive-keyring.gpg] https://packages.nlnetlabs.nl/linux/ubuntu noble main
EOF
  apt-get update
  apt-get install -y routinator

  if ! id -u routinator >/dev/null 2>&1; then
    useradd --system --no-create-home --shell /usr/sbin/nologin routinator
  fi
  install -d -o routinator -g routinator -m 0750 /etc/routinator /var/lib/routinator
  install -m 0644 "${REPO_ROOT}/configs/routinator/slurm.json" /etc/routinator/slurm.json
  install -m 0644 "${REPO_ROOT}/systemd/routinator.service" /etc/systemd/system/routinator.service
  systemctl daemon-reload
  systemctl enable --now routinator.service
else
  systemctl daemon-reload
fi

install -m 0640 -o root -g bird "${REPO_ROOT}/configs/bird/${NODE}.conf" /etc/bird/bird.conf
bird -p -c /etc/bird/bird.conf
systemctl enable --now bird.service
