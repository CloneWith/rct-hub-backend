#!/usr/bin/env bash
# TCP port wait — small companion for distroless + docker compose
set -euo pipefail
host="${1:?usage: wait-for-it.sh host port [timeout]}"
port="${2:?usage: wait-for-it.sh host port [timeout]}"
timeout="${3:-60}"

end=$(( $(date +%s) + timeout ))
echo "→ waiting for $host:$port (timeout=${timeout}s)"

while :; do
    if (echo > /dev/tcp/"$host"/"$port") 2>/dev/null; then
        echo "✓ $host:$port ready"
        exit 0
    fi
    if (( $(date +%s) >= end )); then
        echo "✗ $host:$port not reachable after ${timeout}s" >&2
        exit 1
    fi
    sleep 2
done
