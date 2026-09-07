#!/usr/bin/env bash
# End-to-end deploy driver.
#
#   bash deploy/scripts/deploy.sh build  - build backend image
#   bash deploy/scripts/deploy.sh up     - (re)create the container, run initdb if DB is empty
#   bash deploy/scripts/deploy.sh down   - stop & remove container
#   bash deploy/scripts/deploy.sh logs   - tail logs
#   bash deploy/scripts/deploy.sh backup - mongodump to ./backups/<timestamp>/
#
# Designed to be run on the ECS directly; doesn't need SSH access from outside.

set -euo pipefail

CMD="${1:-help}"
ENV_FILE="${ENV_FILE:-deploy/env/backend.env}"

step() { printf "\n\033[1;34m▸ %s\033[0m\n" "$*"; }
warn() { printf "\033[1;33m! %s\033[0m\n" "$*" >&2; }
die()  { printf "\033[1;31m✗ %s\033[0m\n" "$*" >&2; exit 1; }

[[ -f "$ENV_FILE" ]] || die "$ENV_FILE not found; copy deploy/env/backend.env.example first."

COMPOSE="docker compose -f docker-compose.deploy.yml --env-file $ENV_FILE"

case "$CMD" in
    help|-h|--help)
        grep '^#' "$0" | sed -n '2,/^$/p' | sed 's/^# \{0,1\}//'
        exit 0 ;;

    build)
        step "Building backend image"
        $COMPOSE build ;;

    up)
        step "Booting backend container"
        $COMPOSE up -d
        step "Waiting for /health"
        end=$(( $(date +%s) + 60 ))
        while :; do
            code=$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:8080/health || echo 000)
            if [[ "$code" == "200" ]]; then
                echo "✓ /health is 200"
                break
            fi
            if (( $(date +%s) >= end )); then
                warn "service did not respond on :8080 within 60s; run '$COMPOSE logs' to inspect"
                exit 1
            fi
            sleep 2
        done

        step "Running initdb (idempotent)"
        docker run --rm \
            --env-file "$ENV_FILE" \
            --network host \
            --name rcthub-initdb-tmp \
            rcthub-backend:prod initdb
        echo "✓ initdb done"
        ;;

    down)
        step "Stopping backend"
        $COMPOSE down ;;

    logs)
        $COMPOSE logs -f ;;

    backup)
        bash deploy/scripts/backup.sh ;;

    *)
        die "unknown command: $CMD"
        ;;
esac
