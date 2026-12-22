#!/usr/bin/env bash
set -u -o pipefail
BASE_DIR="${BASE_DIR:-/mnt/newnas}"
CONFIG="${CONFIG:-$HOME/backup_cleanup_newnas.conf}"
LOG_FILE="${LOG_FILE:-$HOME/backup_freshness.log}"
ZABBIX_SERVER="${ZABBIX_SERVER:-zabbix.oglk.lan}"
ZABBIX_HOST="${ZABBIX_HOST:-ubuntu-backup-vm}"
NOW=$(date +%s)
log(){ printf '%s | %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" | tee -a "$LOG_FILE"; }
trim(){ local s="$1"; s="${s##+([[:space:]])}"; s="${s%%+([[:space:]])}"; printf '%s' "$s"; }
shopt -s extglob
send_metric(){ command -v zabbix_sender >/dev/null 2>&1 || return 0; zabbix_sender -z "$ZABBIX_SERVER" -s "$ZABBIX_HOST" -k "$1" -o "$2" >/dev/null 2>&1 || log "⚠ sender: $1"; }

worst=0; stale=0
while IFS='|' read -r folder prefix minym maxage _ || [[ -n "$folder" ]]; do
  folder=$(trim "$folder"); prefix=$(trim "$prefix"); maxage=$(trim "${maxage:-0}")
  [[ -z "$folder" || "$folder" == \#* ]] && continue
  (( maxage <= 0 )) && continue
  dir="$BASE_DIR/$folder"
  if [[ ! -d "$dir" ]]; then log "❌ нет папки $dir"; stale=$((stale+1)); continue; fi
  newest=$(find "$dir" -maxdepth 1 -type f -name "${prefix}_backup_*" -printf '%T@\n' 2>/dev/null | sort -n | tail -n 1)
  if [[ -z "$newest" ]]; then age=9999; else age=$(( (NOW - ${newest%.*}) / 86400 )); fi
  if (( age > maxage )); then stale=$((stale+1)); mark="STALE"; else mark="ok"; fi
  (( age > worst )) && worst=$age
  log "🕒 $folder: возраст последнего бэкапа ${age} дн (порог ${maxage}) — $mark"
done < <(tr -d '\r' < "$CONFIG")

base=$(basename "$BASE_DIR")
send_metric "backup.freshness.worst[$base]" "$worst"
send_metric "backup.freshness.stale[$base]" "$stale"
log "METRICS_FRESHNESS base=$base worst=$worst stale=$stale"
(( stale > 0 )) && exit 2 || exit 0
