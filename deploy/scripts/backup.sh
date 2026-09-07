#!/usr/bin/env bash
# Mongo dump helper — run on the ECS.
#
# Output:
#   ./backups/<UTC-timestamp>/rcthub.archive     (single-file mongodump)
#   ./backups/<UTC-timestamp>/meta.txt           (env fingerprint)
#   ./backups/<UTC-timestamp>/sha256sum.txt      (checksum for upload to OSS)
#
# Restore:
#   mongorestore --uri="$MONGODB_URI" --archive=rcthub.archive --gzip --drop --nsInclude='rcthub.*'
#
# Notes:
#   - mongodump and mongorestore must be installed (apt: mongodb-database-tools).
#   - Backup can be heavy; for short matches, prefer an "after the match" manual
#     trigger, not a cron.

set -euo pipefail

ENV_FILE="${ENV_FILE:-deploy/env/backend.env}"
[[ -f "$ENV_FILE" ]] || { echo "✗ $ENV_FILE missing" >&2; exit 1; }

# shellcheck disable=SC1090
set -a; source "$ENV_FILE"; set +a

STAMP=$(date -u +%Y%m%dT%H%M%SZ)
OUT_DIR="backups/$STAMP"
mkdir -p "$OUT_DIR"

echo "=== fingerprint ==="
{
    echo "stamp=$STAMP"
    echo "host=$(hostname)"
    echo "mongo_db=$MONGODB_NAME"
    # Truncate the password out of the URI when logging
    safe_uri=$(echo "${MONGODB_URI:-}" | sed -E 's#://[^@/]+@#://***:***@#')
    echo "mongo_uri=$safe_uri"
    echo "redis_addr=${REDIS_ADDR:-}"
} > "$OUT_DIR/meta.txt"

cat "$OUT_DIR/meta.txt"

echo
echo "=== mongodump ==="
mongodump \
    --uri "${MONGODB_URI:?}" \
    --gzip --archive="$OUT_DIR/rcthub.archive"

echo
echo "=== sha256 ==="
( cd "$OUT_DIR" && sha256sum rcthub.archive > sha256sum.txt )
cat "$OUT_DIR/sha256sum.txt"

echo
echo "✓ backup at $OUT_DIR"
echo "  next: upload to OSS / 阿里云归档"
