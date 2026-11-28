#!/usr/bin/env bash
set -euo pipefail

# Configure 1 GB RAM host guardrails: zram (zstd, 50%, prio 100),
# 1 GiB disk swapfile (prio 10), sshd OOM protection, and bounded journald.

if [[ $EUID -ne 0 ]]; then
  echo "setup-memory-guard.sh must run as root" >&2
  exit 1
fi

export DEBIAN_FRONTEND=noninteractive
if ! dpkg -s zram-tools >/dev/null 2>&1; then
  apt-get update
  apt-get install -y zram-tools
fi

cat <<'EOF' >/etc/default/zramswap
ALGO=zstd
PERCENT=50
PRIORITY=100
EOF

systemctl enable --now zramswap.service
systemctl restart zramswap.service

if [[ ! -f /swapfile ]]; then
  fallocate -l 1G /swapfile || dd if=/dev/zero of=/swapfile bs=1M count=1024 status=none
  chmod 0600 /swapfile
  mkswap /swapfile
fi

chmod 0600 /swapfile
if ! swapon --show=NAME --noheadings | grep -qx "/swapfile"; then
  swapon -p 10 /swapfile
fi

if ! grep -qE '^/swapfile\s+' /etc/fstab; then
  printf '/swapfile none swap sw,pri=10 0 0\n' >>/etc/fstab
fi

cat <<'EOF' >/etc/sysctl.d/90-memory-guard.conf
vm.swappiness=60
vm.vfs_cache_pressure=100
EOF
sysctl -p /etc/sysctl.d/90-memory-guard.conf

install -d -m 0755 /etc/systemd/system/ssh.service.d
cat <<'EOF' >/etc/systemd/system/ssh.service.d/oom.conf
[Service]
OOMScoreAdjust=-900
EOF

install -d -m 0755 /etc/systemd/journald.conf.d
cat <<'EOF' >/etc/systemd/journald.conf.d/size.conf
[Journal]
SystemMaxUse=64M
RuntimeMaxUse=16M
EOF

systemctl daemon-reload
systemctl restart systemd-journald
if systemctl list-unit-files ssh.service >/dev/null 2>&1; then
  systemctl try-restart ssh.service || true
fi

swapon --show
free -m
