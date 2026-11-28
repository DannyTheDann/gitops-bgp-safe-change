#!/usr/bin/env bash
set -euo pipefail

# Validate and apply a BIRD configuration using configure timeout/confirm/undo.
# Pre-creates bird:bird /var/log/bird/bird.log before bird -p so syntax checks do not fail on log permissions.

CANDIDATE=""
TARGET="/etc/bird/bird.conf"
SOCKET="/run/bird/bird.ctl"
TIMEOUT_SEC=60

usage() {
  cat <<'EOF' >&2
Usage: bird-apply.sh [--target /etc/bird/bird.conf] [--socket /run/bird/bird.ctl] <candidate.conf>
EOF
  exit 2
}

while [[ $# -gt 0 ]]; do
  case "$1" in
  --target)
    [[ $# -ge 2 ]] || usage
    TARGET="$2"
    shift 2
    ;;
  --socket)
    [[ $# -ge 2 ]] || usage
    SOCKET="$2"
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

if [[ $EUID -ne 0 ]]; then
  echo "bird-apply.sh must run as root" >&2
  exit 1
fi

install -d -o bird -g bird -m 0750 /var/log/bird
if [[ ! -e /var/log/bird/bird.log ]]; then
  install -o bird -g bird -m 0640 /dev/null /var/log/bird/bird.log
else
  chown bird:bird /var/log/bird/bird.log
  chmod 0640 /var/log/bird/bird.log
fi

bird -p -c "$CANDIDATE"

BACKUP=""
if [[ -f $TARGET && "$(readlink -f "$CANDIDATE")" != "$(readlink -f "$TARGET")" ]]; then
  BACKUP="${TARGET}.pre-apply.bak"
  cp -a "$TARGET" "$BACKUP"
  install -m 0640 -o root -g bird "$CANDIDATE" "$TARGET"
elif [[ ! -f $TARGET ]]; then
  install -d -m 0755 "$(dirname "$TARGET")"
  install -m 0640 -o root -g bird "$CANDIDATE" "$TARGET"
fi

if ! birdc -s "$SOCKET" configure timeout "$TIMEOUT_SEC"; then
  echo "birdc configure failed; restoring previous config" >&2
  if [[ -n $BACKUP && -f $BACKUP ]]; then
    mv -f "$BACKUP" "$TARGET"
  fi
  exit 1
fi

probe_ok=1
proto_out="$(birdc -s "$SOCKET" show protocols || true)"
if [[ -z $proto_out ]] || grep -qiE '\b(error|syntax)\b' <<<"$proto_out"; then
  probe_ok=0
fi

if grep -qE '^protocol\s+rpki\b' "$TARGET"; then
  if ! grep -qE '\brpki' <<<"$proto_out"; then
    probe_ok=0
  fi
fi

if [[ $probe_ok -ne 1 ]]; then
  echo "Post-apply probe failed; rolling back via birdc configure undo" >&2
  birdc -s "$SOCKET" configure undo || true
  if [[ -n $BACKUP && -f $BACKUP ]]; then
    mv -f "$BACKUP" "$TARGET"
  fi
  exit 1
fi

birdc -s "$SOCKET" configure confirm
if [[ -n $BACKUP && -f $BACKUP ]]; then
  rm -f "$BACKUP"
fi

birdc -s "$SOCKET" show protocols all
