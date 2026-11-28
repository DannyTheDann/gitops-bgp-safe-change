#!/usr/bin/env bash
set -euo pipefail

# Validate and apply an nftables ruleset behind a systemd-run dead-man's rollback timer.
# Requires a fresh external SSH handshake (never localhost) before disarming rollback.

CANDIDATE=""
REMOTE_HOST=""
VERIFY_PEER=""
PUBLIC_IP=""
ROLLBACK_WINDOW="3min"
BACKUP_PATH="/root/nft-backup.nft"

usage() {
  cat <<'EOF' >&2
Usage:
  Operator mode: nft-apply.sh --remote <vps-public-ip-or-alias> [--timeout 3min] <candidate.nft>
  Local VPS mode: nft-apply.sh [--verify-peer <peer-ssh> --public-ip <vps-public-ip>] [--timeout 3min] <candidate.nft>
EOF
  exit 2
}

reject_loopback_target() {
  local target="$1"
  local host="${target##*@}"
  case "$host" in
  localhost | localhost.* | 127.* | ::1 | "[::1]")
    echo "Refusing loopback verification target '$target'; external SSH handshake required" >&2
    exit 1
    ;;
  esac
}

while [[ $# -gt 0 ]]; do
  case "$1" in
  --remote)
    [[ $# -ge 2 ]] || usage
    REMOTE_HOST="$2"
    shift 2
    ;;
  --verify-peer)
    [[ $# -ge 2 ]] || usage
    VERIFY_PEER="$2"
    shift 2
    ;;
  --public-ip)
    [[ $# -ge 2 ]] || usage
    PUBLIC_IP="$2"
    shift 2
    ;;
  --timeout)
    [[ $# -ge 2 ]] || usage
    ROLLBACK_WINDOW="$2"
    shift 2
    ;;
  -*)
    usage
    ;;
  *)
    [[ -z $CANDIDATE ]] || usage
    CANDIDATE="$1"
    shift
    ;;
  esac
done

[[ -n $CANDIDATE && -f $CANDIDATE ]] || usage

ssh_fresh() {
  local host="$1"
  shift
  ssh -o BatchMode=yes -o ConnectTimeout=5 -o ControlMaster=no -o ControlPath=none "$host" "$@"
}

if [[ -n $REMOTE_HOST ]]; then
  reject_loopback_target "$REMOTE_HOST"
  remote_tmp="/tmp/candidate-ruleset-$$.nft"
  scp -o BatchMode=yes -o ConnectTimeout=5 -o ControlMaster=no -o ControlPath=none \
    "$CANDIDATE" "${REMOTE_HOST}:${remote_tmp}"

  ssh_fresh "$REMOTE_HOST" "sudo bash -s -- '$remote_tmp' '$BACKUP_PATH' '$ROLLBACK_WINDOW'" <<'REMOTE_EOF'
set -euo pipefail
cand="$1"
backup="$2"
window="$3"
trap 'rm -f "$cand"' EXIT

nft -c -f "$cand"
nft list ruleset >"$backup"
chmod 0600 "$backup"

systemctl stop nft-rollback.timer 2>/dev/null || true
systemctl reset-failed nft-rollback.service nft-rollback.timer 2>/dev/null || true
systemd-run --unit=nft-rollback --on-active="$window" /usr/sbin/nft -f "$backup"

nft -f "$cand"
REMOTE_EOF

  echo "Verifying connectivity with a fresh second SSH handshake against $REMOTE_HOST..."
  if ssh_fresh "$REMOTE_HOST" "sudo systemctl stop nft-rollback.timer"; then
    echo "Fresh second SSH handshake succeeded; nft-rollback.timer stopped."
  else
    echo "Fresh SSH check failed; nft-rollback.timer remains armed to restore $BACKUP_PATH." >&2
    exit 1
  fi
  exit 0
fi

if [[ $EUID -ne 0 ]]; then
  echo "Local nft-apply.sh mode must run as root" >&2
  exit 1
fi

nft -c -f "$CANDIDATE"
nft list ruleset >"$BACKUP_PATH"
chmod 0600 "$BACKUP_PATH"

systemctl stop nft-rollback.timer 2>/dev/null || true
systemctl reset-failed nft-rollback.service nft-rollback.timer 2>/dev/null || true
systemd-run --unit=nft-rollback --on-active="$ROLLBACK_WINDOW" /usr/sbin/nft -f "$BACKUP_PATH"

nft -f "$CANDIDATE"

if [[ -n $VERIFY_PEER || -n $PUBLIC_IP ]]; then
  [[ -n $VERIFY_PEER && -n $PUBLIC_IP ]] || usage
  reject_loopback_target "$VERIFY_PEER"
  reject_loopback_target "$PUBLIC_IP"
  echo "Triggering fresh SSH handshake from peer $VERIFY_PEER to $PUBLIC_IP..."
  if ssh_fresh "$VERIFY_PEER" \
    "ssh -o BatchMode=yes -o ConnectTimeout=5 -o ControlMaster=no -o ControlPath=none '$PUBLIC_IP' true"; then
    systemctl stop nft-rollback.timer
    echo "External peer SSH handshake succeeded; nft-rollback.timer stopped."
  else
    echo "External peer SSH check failed; leaving nft-rollback.timer armed." >&2
    exit 1
  fi
else
  cat <<EOF
Candidate ruleset loaded and nft-rollback.timer armed for ${ROLLBACK_WINDOW}.
Confirm reachability from an external host with a fresh SSH handshake:
  ssh -o BatchMode=yes -o ConnectTimeout=5 -o ControlMaster=no <vps-public-ip> 'sudo systemctl stop nft-rollback.timer'
EOF
fi
