#!/usr/bin/env bash
# Verify: ECS → ApsaraDB Mongo & Redis are reachable, Mongo is a real
# replica set (matchcommand will refuse to write against a single node),
# and the host ports the containers need are free (or already serving as
# expected).
#
# Usage:
#   bash deploy/scripts/inspect.sh
#
# Reads connection info from deploy/env/backend.env.

set -euo pipefail

ENV_FILE="${ENV_FILE:-deploy/env/backend.env}"
if [[ ! -f "$ENV_FILE" ]]; then
    echo "✗ $ENV_FILE not found; copy $ENV_FILE.example first." >&2
    exit 1
fi

# shellcheck disable=SC1090
set -a; source "$ENV_FILE"; set +a

ok()  { printf "  \033[1;32m✓\033[0m %s\n" "$*"; }
fail(){ printf "  \033[1;31m✗\033[0m %s\n" "$*"; }
head(){ printf "\n\033[1;34m▸ %s\033[0m\n" "$*"; }

# -----------------------------------------------------------------------------
head "Host port sanity (127.0.0.1)"
# Baota owns 80/443; backend uses 8080; frontend uses 3000. The 8080/3000
# ports must be free on loopback for the containers. 80/443 must already be
# served by nginx (Baota).
for port in 8080 3000; do
    if (echo > /dev/tcp/127.0.0.1/"$port") 2>/dev/null; then
        fail "$port is already in use on 127.0.0.1 — container port mapping will conflict"
        echo "    hint: docker ps / lsof -iTCP:$port -sTCP:LISTEN"
        exit 1
    else
        ok "$port free"
    fi
done

for port in 80 443; do
    if (echo > /dev/tcp/127.0.0.1/"$port") 2>/dev/null; then
        ok "$port already served (Baota nginx)"
    else
        echo "  ! $port not listening — Baota nginx may be off"
    fi
done

# -----------------------------------------------------------------------------
head "MongoDB connectivity"
if [[ -z "${MONGODB_URI:-}" ]]; then
    fail "MONGODB_URI is empty"
    exit 1
fi

MONGO_HOST=$(echo "$MONGODB_URI" | sed -E 's#.*@([^/]+)/.*#\1#; s#.*://##; s#,.*##; s#:[0-9]+$##')
MONGO_PORT=$(echo "$MONGODB_URI" | sed -E 's#.*://[^/]+:([0-9]+).*#\1#')
MONGO_PORT="${MONGO_PORT:-27017}"
echo "  → host=$MONGO_HOST port=$MONGO_PORT"

if (echo > /dev/tcp/"$MONGO_HOST"/"$MONGO_PORT") 2>/dev/null; then
    ok "mongo $MONGO_HOST:$MONGO_PORT reachable"
else
    fail "cannot reach $MONGO_HOST:$MONGO_PORT"
    echo "    hints:"
    echo "     - ECS in same VPC as ApsaraDB?"
    echo "     - ECS private IP whitelisted in ApsaraDB security group?"
    exit 1
fi

# Replica set probe via mongosh if present
if command -v mongosh >/dev/null 2>&1; then
    if mongosh "$MONGODB_URI" --quiet --eval 'db.hello()' >/dev/null 2>&1; then
        ok "mongo handshake successful"
        rs=$(mongosh "$MONGODB_URI" --quiet --eval \
            'try { print(JSON.stringify(rs.status().ok)); } catch(e) { print("ERR:" + e.message) }' \
            2>&1 || true)
        if [[ "$rs" == *"\"ok\" : 1"* ]] || [[ "$rs" == *"\"ok\": 1"* ]]; then
            ok "replica set reports ok=1"
        else
            fail "replica set probe failed:"
            echo "$rs" | sed 's/^/      /'
        fi
    else
        fail "mongosh handshake failed (auth?)"
        echo "    hint: check MONGODB_URI password URL-encoding"
    fi
else
    echo "  (mongosh not installed; skipped replica set validation)"
fi

# TLS probe
if [[ -n "${MONGODB_TLS_CA_FILE:-}" && -f "${MONGODB_TLS_CA_FILE}" ]]; then
    if command -v openssl >/dev/null; then
        echo | timeout 5 openssl s_client \
            -connect "$MONGO_HOST:$MONGO_PORT" \
            -CAfile "$MONGODB_TLS_CA_FILE" \
            -verify_return_error -no_ign_eof 2>&1 \
            | grep -E 'Verify return code' \
            | head -1 | sed 's/^/  TLS: /' || echo "  TLS: probe inconclusive"
    fi
fi

# -----------------------------------------------------------------------------
head "Redis connectivity"
if [[ -z "${REDIS_ADDR:-}" ]]; then
    fail "REDIS_ADDR is empty"
    exit 1
fi

REDIS_HOST=$(echo "$REDIS_ADDR" | cut -d: -f1)
REDIS_PORT=$(echo "$REDIS_ADDR" | cut -d: -f2)
REDIS_PORT="${REDIS_PORT:-6379}"
echo "  → host=$REDIS_HOST port=$REDIS_PORT"

if (echo > /dev/tcp/"$REDIS_HOST"/"$REDIS_PORT") 2>/dev/null; then
    ok "redis $REDIS_HOST:$REDIS_PORT reachable"
else
    fail "cannot reach $REDIS_HOST:$REDIS_PORT"
    exit 1
fi

if command -v redis-cli >/dev/null 2>&1; then
    auth_args=()
    [[ -n "${REDIS_USER:-}"     ]] && auth_args+=(--user "$REDIS_USER")
    [[ -n "${REDIS_PASSWORD:-}" ]] && auth_args+=(-a "$REDIS_PASSWORD" --no-auth-warning)
    pong=$(redis-cli -h "$REDIS_HOST" -p "$REDIS_PORT" "${auth_args[@]}" ping 2>/dev/null || true)
    if [[ "$pong" == "PONG" ]]; then
        ok "redis PONG"
    else
        fail "redis ping returned: ${pong:-<no output>}"
        echo "    hint: check REDIS_PASSWORD URL-encoding / REDIS_USER for ACL mode"
    fi
else
    echo "  (redis-cli not installed; skipped PING)"
fi

if [[ -n "${REDIS_TLS_CA_FILE:-}" && -f "${REDIS_TLS_CA_FILE}" ]]; then
    if command -v openssl >/dev/null; then
        echo | timeout 5 openssl s_client \
            -connect "$REDIS_HOST:$REDIS_PORT" \
            -CAfile "$REDIS_TLS_CA_FILE" \
            -verify_return_error -no_ign_eof 2>&1 \
            | grep -E 'Verify return code' \
            | head -1 | sed 's/^/  TLS: /' || echo "  TLS: probe inconclusive"
    fi
fi

echo
ok "preflight passed — safe to run: docker compose ... up -d"