#!/usr/bin/env bash
set -Eeuo pipefail
umask 077

cd /opt/infra
set -a
source .env.infra
set +a

: "${POSTGRES_DB:?POSTGRES_DB is required}"
: "${POSTGRES_USER:?POSTGRES_USER is required}"

CONTAINER=online-courses-db
BACKUP_DIR=/var/backups/online-courses/postgres
STAMP="$(date -u +%Y%m%dT%H%M%SZ)-$$"

install -d -o root -g root -m 700 "$BACKUP_DIR"

exec 9>/run/lock/online-courses-db-backup.lock
flock -n 9 || { echo "Another DB backup is running" >&2; exit 1; }

DB_TMP=$(mktemp "$BACKUP_DIR/.db.XXXXXX")
GLOBALS_TMP=$(mktemp "$BACKUP_DIR/.globals.XXXXXX")
cleanup() { rm -f "$DB_TMP" "$GLOBALS_TMP"; }
trap cleanup EXIT

# Custom-format dump: phù hợp để khôi phục bằng pg_restore
docker exec "$CONTAINER" pg_dump \
  -U "$POSTGRES_USER" -d "$POSTGRES_DB" -Fc > "$DB_TMP"

test -s "$DB_TMP"
docker exec -i "$CONTAINER" pg_restore --list < "$DB_TMP" >/dev/null

# Lưu roles và quyền toàn cluster; file này cũng là dữ liệu nhạy cảm
docker exec "$CONTAINER" pg_dumpall \
  -U "$POSTGRES_USER" --globals-only > "$GLOBALS_TMP"
test -s "$GLOBALS_TMP"

DB_OUT="$BACKUP_DIR/${POSTGRES_DB}_${STAMP}.dump"
GLOBALS_OUT="$BACKUP_DIR/globals_${STAMP}.sql"
mv "$DB_TMP" "$DB_OUT"
mv "$GLOBALS_TMP" "$GLOBALS_OUT"
trap - EXIT

(
  cd "$BACKUP_DIR"
  sha256sum "$(basename "$DB_OUT")" "$(basename "$GLOBALS_OUT")" \
    > "$(basename "$DB_OUT").sha256"
)

# Giữ bản local 14 ngày; bản off-site cần retention riêng
find "$BACKUP_DIR" -type f \
  \( -name '*.dump' -o -name '*.sql' -o -name '*.sha256' \) \
  -mtime +14 -delete

echo "Backup OK: $DB_OUT"