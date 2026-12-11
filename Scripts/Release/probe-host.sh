#!/bin/bash
# Read-only host probe for ubuntu@dockerun.com before solidifying public SUFeedURL.
set -euo pipefail

host="${1:-ubuntu@dockerun.com}"
dry_run="${XTOOLS_PROBE_DRY_RUN:-0}"

if [[ "$dry_run" == "1" ]]; then
  cat <<JSON
{"host":"$host","mode":"dry-run","home":"/home/ubuntu","releaseRoot":"/home/ubuntu/workspace/xtools/release","tls443":"pending-live-check"}
JSON
  exit 0
fi

ssh -o BatchMode=yes -o ConnectTimeout=8 "$host" 'bash -s' <<'REMOTE'
set -euo pipefail
printf 'HOST=%s\n' "$(hostname)"
printf 'HOME=%s\n' "$HOME"
printf 'RELEASE_ROOT=%s\n' "$HOME/workspace/xtools/release"
if command -v openresty >/dev/null 2>&1; then
  openresty -v 2>&1 || true
elif command -v nginx >/dev/null 2>&1; then
  nginx -v 2>&1 || true
else
  echo "WEB_SERVER=not-found-in-path"
fi
REMOTE
