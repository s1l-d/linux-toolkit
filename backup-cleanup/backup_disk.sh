#!/usr/bin/env bash
set -u -o pipefail
ZABBIX_SERVER="${ZABBIX_SERVER:-zabbix.oglk.lan}"
ZABBIX_HOST="${ZABBIX_HOST:-ubuntu-backup-vm}"
LOG_FILE="${LOG_FILE:-$HOME/backup_disk.log}"
log(){ printf '%s | %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" | tee -a "$LOG_FILE"; }
send_metric(){ command -v zabbix_sender >/dev/null 2>&1 || return 0; zabbix_sender -z "$ZABBIX_SERVER" -s "$ZABBIX_HOST" -k "$1" -o "$2" >/dev/null 2>&1 || log "⚠ sender: $1"; }
for m in /mnt/sqlbackup /mnt/newnas; do
  b=$(basename "$m")
  if ! mountpoint -q "$m"; then log "❌ $m не смонтирован"; send_metric "backup.disk.pused[$b]" 100; continue; fi
  p=$(df --output=pcent "$m" | tail -n 1 | tr -d ' %')
  send_metric "backup.disk.pused[$b]" "$p"
  log "💾 $m: занято ${p}%"
done
