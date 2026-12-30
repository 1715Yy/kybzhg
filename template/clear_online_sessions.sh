#!/usr/bin/env bash
# Clear all online_sessions daily at 03:00 Asia/Shanghai; never touches servers.
set -u
WORK_DIR=${WORK_DIR:-/dashboard}
DB="$WORK_DIR/data/sqlite.db"
LOCK="$WORK_DIR/.database-maintenance.lock"
STAMP="$WORK_DIR/.online-sessions-last-cleanup"
if [ "${1:-}" = "--scheduled" ]; then
  [ "$(TZ=Asia/Shanghai date +%H)" = 03 ] || exit 0
fi
command -v flock >/dev/null && command -v sqlite3 >/dev/null || { echo 'missing flock or sqlite3' >&2; exit 1; }
[ -f "$DB" ] || { echo 'database missing; abort' >&2; exit 1; }
exec 9>"$LOCK" || exit 1
flock -n 9 || { echo 'database maintenance busy; skipped' >&2; exit 1; }
today=$(TZ=Asia/Shanghai date +%F)
if [ "${1:-}" = "--scheduled" ] && [ -f "$STAMP" ] && [ "$(cat "$STAMP")" = "$today" ]; then exit 0; fi
result=$(sqlite3 -bail "$DB" <<'SQL'
.timeout 30000
BEGIN IMMEDIATE;
DELETE FROM online_sessions;
SELECT changes();
COMMIT;
VACUUM;
SQL
) || { echo 'session cleanup failed' >&2; exit 1; }
printf '%s\n' "$today" > "$STAMP" || { echo 'stamp write failed' >&2; exit 1; }
printf '[%s] cleared online_sessions: %s rows\n' "$(TZ=Asia/Shanghai date '+%F %T %z')" "$result"
