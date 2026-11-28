#!/usr/bin/env bash
set -euo pipefail

# Install VictoriaMetrics v1.157.0 (hub), vmagent v1.157.0 (edge), and node_exporter v1.13.1
# using SHA-256 checksums published with the upstream releases.

VM_VERSION="v1.157.0"
NE_VERSION="1.13.1"
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ROLE=""

usage() {
  cat <<'EOF' >&2
Usage: install-telemetry.sh --role <hub|edge>
EOF
  exit 2
}

while [[ $# -gt 0 ]]; do
  case "$1" in
  --role)
    [[ $# -ge 2 ]] || usage
    ROLE="$2"
    shift 2
    ;;
  *)
    usage
    ;;
  esac
done

if [[ $ROLE != "hub" && $ROLE != "edge" ]]; then
  usage
fi

if [[ $EUID -ne 0 ]]; then
  echo "install-telemetry.sh must run as root" >&2
  exit 1
fi

TMPDIR="$(mktemp -d)"
cleanup() {
  rm -rf "$TMPDIR"
}
trap cleanup EXIT

ensure_user() {
  local user="$1"
  if ! id -u "$user" >/dev/null 2>&1; then
    useradd --system --no-create-home --shell /usr/sbin/nologin "$user"
  fi
}

fetch_and_verify() {
  local base_url="$1"
  local archive="$2"
  local checksum_file="$3"

  curl -fsSL "${base_url}/${archive}" -o "${TMPDIR}/${archive}"
  curl -fsSL "${base_url}/${checksum_file}" -o "${TMPDIR}/${checksum_file}"
  (
    cd "$TMPDIR"
    grep -F " ${archive}" "$checksum_file" | sha256sum -c -
  )
}

install_node_exporter() {
  local base_url="https://github.com/prometheus/node_exporter/releases/download/v${NE_VERSION}"
  local archive="node_exporter-${NE_VERSION}.linux-amd64.tar.gz"

  ensure_user "node_exporter"
  fetch_and_verify "$base_url" "$archive" "sha256sums.txt"
  tar -xzf "${TMPDIR}/${archive}" -C "$TMPDIR"
  install -m 0755 -o root -g root \
    "${TMPDIR}/node_exporter-${NE_VERSION}.linux-amd64/node_exporter" \
    /usr/local/bin/node_exporter
  install -m 0644 "${REPO_ROOT}/systemd/node_exporter.service" \
    /etc/systemd/system/node_exporter.service
}

install_victoriametrics_hub() {
  local base_url="https://github.com/VictoriaMetrics/VictoriaMetrics/releases/download/${VM_VERSION}"
  local archive="victoria-metrics-linux-amd64-${VM_VERSION}.tar.gz"
  local checksum="victoria-metrics-linux-amd64-${VM_VERSION}_checksums.txt"

  ensure_user "victoria-metrics"
  fetch_and_verify "$base_url" "$archive" "$checksum"
  tar -xzf "${TMPDIR}/${archive}" -C "$TMPDIR"
  install -m 0755 -o root -g root \
    "${TMPDIR}/victoria-metrics-prod" \
    /usr/local/bin/victoria-metrics-prod
  install -d -m 0750 -o victoria-metrics -g victoria-metrics /etc/victoria-metrics
  install -d -m 0750 -o victoria-metrics -g victoria-metrics /var/lib/victoria-metrics
  install -m 0640 -o root -g victoria-metrics \
    "${REPO_ROOT}/baseline/prometheus/victoria-metrics-scrape.yml" \
    /etc/victoria-metrics/scrape.yml
  install -m 0644 "${REPO_ROOT}/systemd/victoriametrics.service" \
    /etc/systemd/system/victoriametrics.service
}

install_vmagent_edge() {
  local base_url="https://github.com/VictoriaMetrics/VictoriaMetrics/releases/download/${VM_VERSION}"
  local archive="vmutils-linux-amd64-${VM_VERSION}.tar.gz"
  local checksum="vmutils-linux-amd64-${VM_VERSION}_checksums.txt"

  ensure_user "vmagent"
  fetch_and_verify "$base_url" "$archive" "$checksum"
  tar -xzf "${TMPDIR}/${archive}" -C "$TMPDIR"
  install -m 0755 -o root -g root \
    "${TMPDIR}/vmagent-prod" \
    /usr/local/bin/vmagent-prod
  install -d -m 0750 -o vmagent -g vmagent /etc/vmagent
  install -d -m 0750 -o vmagent -g vmagent /var/lib/vmagent/tmp
  install -m 0640 -o root -g vmagent \
    "${REPO_ROOT}/baseline/prometheus/vmagent-scrape.yml" \
    /etc/vmagent/scrape.yml
  install -m 0644 "${REPO_ROOT}/systemd/vmagent.service" \
    /etc/systemd/system/vmagent.service
}

install_node_exporter

if [[ $ROLE == "hub" ]]; then
  install_victoriametrics_hub
else
  install_vmagent_edge
fi

systemctl daemon-reload
systemctl enable --now node_exporter.service
if [[ $ROLE == "hub" ]]; then
  systemctl enable --now victoriametrics.service
else
  systemctl enable --now vmagent.service
fi
