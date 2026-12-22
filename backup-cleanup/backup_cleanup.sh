#!/usr/bin/env bash
# ============================================================
# Универсальная очистка SQL-бэкапов на NAS (Linux)
# Конфиг: папка|префикс имён|минимальная дата (YYYY-MM)
# Правила по каждой папке:
#   - файлы до минимальной даты не трогаем
#   - текущий (и будущие) месяцы не трогаем
#   - в каждом обработанном месяце оставляем ВСЕ файлы за самый
#     поздний день, за который есть бэкапы (страховка)
#   - остальное в этом месяце удаляем
# По умолчанию ТЕСТ. Боевой запуск: --apply
# Метрики: лог + journal + zabbix_sender (только в apply)
# ============================================================
set -u -o pipefail
shopt -s extglob

# ---------------- НАСТРОЙКИ ----------------
BASE_DIR="${BASE_DIR:-/mnt/sqlbackup}"
CONFIG="${CONFIG:-$HOME/backup_cleanup.conf}"
LOG_FILE="${LOG_FILE:-$HOME/backup_cleanup.log}"
RECURSIVE=false
ZABBIX_SERVER="${ZABBIX_SERVER:-zabbix.oglk.lan}"
ZABBIX_HOST="${ZABBIX_HOST:-ubuntu-backup-vm}"
# -------------------------------------------

APPLY=false; ONLY=""; ALLOW_UNMOUNTED=false
while (( $# )); do
  case "$1" in
    --apply) APPLY=true ;;
    --only) ONLY="${2:-}"; shift ;;
    --config) CONFIG="${2:-}"; shift ;;
    --base) BASE_DIR="${2:-}"; shift ;;
    --allow-unmounted) ALLOW_UNMOUNTED=true ;;
    -h|--help) echo "Usage: $0 [--apply] [--only FOLDER] [--config F] [--base DIR] [--allow-unmounted]"; exit 0 ;;
    *) echo "Неизвестный аргумент: $1"; exit 1 ;;
  esac
  shift
done

mkdir -p "$(dirname "$LOG_FILE")" 2>/dev/null
touch "$LOG_FILE" 2>/dev/null || LOG_FILE=/dev/null
log() { printf '%s | %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" | tee -a "$LOG_FILE"; }
trim() { local s="$1"; s="${s##+([[:space:]])}"; s="${s%%+([[:space:]])}"; printf '%s' "$s"; }
send_metric() {
  command -v zabbix_sender >/dev/null 2>&1 || return 0
  zabbix_sender -z "$ZABBIX_SERVER" -s "$ZABBIX_HOST" -k "$1" -o "$2" >/dev/null 2>&1 \
    || log "⚠ zabbix_sender: не отправилось $1=$2"
}

# lock свой на каждую базу, чтобы две очистки не блокировали друг друга
exec 9>"/tmp/backup_cleanup.$(id -u).$(basename "$BASE_DIR").lock" || exit 1
flock -n 9 || { log "Другой экземпляр уже работает — выход"; exit 1; }

[[ -d "$BASE_DIR" ]] || { log "ОШИБКА: BASE_DIR недоступен: $BASE_DIR"; exit 1; }
if ! $ALLOW_UNMOUNTED && ! mountpoint -q "$BASE_DIR"; then
  log "ОШИБКА: $BASE_DIR не смонтирован (NAS отвалился?). Для песочницы: --allow-unmounted"; exit 1
fi
[[ -r "$CONFIG" ]] || { log "ОШИБКА: нет конфига $CONFIG"; exit 1; }

CUR_YM=$(( $(date +%Y) * 100 + 10#$(date +%m) ))
FOUND_T=0; KEPT_T=0; PLAN_T=0; DEL_T=0; ERR_TOTAL=0
if $APPLY; then MODE="БОЕВОЙ"; else MODE="ТЕСТ"; fi
log "=== Очистка бэкапов | режим: $MODE | база: $BASE_DIR | текущий месяц: ${CUR_YM:0:4}-${CUR_YM:4:2} ==="

process_folder() {
  local folder="$1" prefix="$2" min_ym="$3"
  local dir="$BASE_DIR/$folder"
  log "--- Папка: $folder | маска: ${prefix}_backup_* | минимум: $min_ym ---"
  if [[ ! -d "$dir" ]]; then
    log "❌ каталог не найден: $dir"; ERR_TOTAL=$((ERR_TOTAL+1)); return
  fi
  if ! ls -- "$dir" >/dev/null 2>&1; then
    log "❌ нет прав на чтение папки: $dir — проверь ACL backup_linux на NAS"; ERR_TOTAL=$((ERR_TOTAL+1)); return
  fi

  local -A MAXDAY=() DELCNT=()
  local PATHS=() YMD=() YM=()
  local found=0 so=0 sc=0 sn=0
  local f name y m d ym ymd i mk kd
  local FIND_OPTS=(); $RECURSIVE || FIND_OPTS+=(-maxdepth 1)

  while IFS= read -r -d '' f; do
    name=${f##*/}
    if [[ $name =~ ^${prefix}_backup_([0-9]{4})_([0-9]{2})_([0-9]{2})_([0-9]{6}) ]]; then
      y=$((10#${BASH_REMATCH[1]})); m=$((10#${BASH_REMATCH[2]})); d=$((10#${BASH_REMATCH[3]}))
      if (( m<1 || m>12 || d<1 || d>31 )); then sn=$((sn+1)); log "⚠ битая дата: $name"; continue; fi
      ym=$((y*100+m)); ymd=$((ym*100+d))
      if (( ym < min_ym )); then so=$((so+1)); continue; fi
      if (( ym >= CUR_YM )); then sc=$((sc+1)); continue; fi
      PATHS+=("$f"); YMD+=("$ymd"); YM+=("$ym")
      (( ymd > ${MAXDAY[$ym]:-0} )) && MAXDAY[$ym]=$ymd
      found=$((found+1))
    else
      sn=$((sn+1))
    fi
  done < <(find "$dir" "${FIND_OPTS[@]}" -type f -name "${prefix}_backup_*" -print0)

  local KEEP_I=() DEL_I=()
  for i in "${!PATHS[@]}"; do
    if (( YMD[i] == MAXDAY[${YM[i]}] )); then KEEP_I+=("$i")
    else DEL_I+=("$i"); mk=${YM[i]}; DELCNT[$mk]=$(( ${DELCNT[$mk]:-0}+1 )); fi
  done

  if (( ${#MAXDAY[@]} > 0 )); then
    for mk in $(printf '%s\n' "${!MAXDAY[@]}" | sort); do
      kd=${MAXDAY[$mk]}
      log "📅 $folder ${mk:0:4}-${mk:4:2}: оставляю всё за ${kd:6:2}-е, к удалению: ${DELCNT[$mk]:-0}"
    done
  fi

  local deleted=0 errors=0
  for i in "${KEEP_I[@]}"; do log "   🛡 [$folder] ${PATHS[i]##*/}"; done
  for i in "${DEL_I[@]}"; do
    f=${PATHS[i]}
    if $APPLY; then
      if rm -f -- "$f"; then deleted=$((deleted+1)); log "   🗑 [$folder] удалён: ${f##*/}"
      else errors=$((errors+1)); log "   ❌ [$folder] НЕ удалён: ${f##*/}"; fi
    else
      log "   [ТЕСТ][$folder] будет удалён: ${f##*/}"
    fi
  done

  log "METRICS folder=\"$folder\" found=$found kept=${#KEEP_I[@]} planned=${#DEL_I[@]} deleted=$deleted errors=$errors skip_old=$so skip_cur=$sc skip_name=$sn"
  FOUND_T=$((FOUND_T+found)); KEPT_T=$((KEPT_T+${#KEEP_I[@]})); PLAN_T=$((PLAN_T+${#DEL_I[@]}))
  DEL_T=$((DEL_T+deleted)); ERR_TOTAL=$((ERR_TOTAL+errors))
}

# || [[ -n "$folder" ]] — обработка последней строки конфига без перевода строки
while IFS='|' read -r folder prefix minym _ || [[ -n "$folder" ]]; do
  folder=$(trim "$folder"); prefix=$(trim "$prefix"); minym=$(trim "$minym")
  [[ -z "$folder" || "$folder" == \#* ]] && continue
  if [[ -n "$ONLY" && "$folder" != "$ONLY" ]]; then continue; fi
  if [[ -z "$prefix" || ! "$minym" =~ ^[0-9]{4}-[0-9]{2}$ ]]; then
    log "❌ битая строка конфига для '$folder'"; ERR_TOTAL=$((ERR_TOTAL+1)); continue
  fi
  process_folder "$folder" "$prefix" "$(( 10#${minym:0:4}*100 + 10#${minym:5:2} ))"
done < <(tr -d '\r' < "$CONFIG")

log "=== ИТОГО: найдено=$FOUND_T оставлено=$KEPT_T план=$PLAN_T удалено=$DEL_T ошибок=$ERR_TOTAL ==="
log "METRICS_TOTAL dry_run=$( $APPLY && echo 0 || echo 1 ) found=$FOUND_T kept=$KEPT_T planned=$PLAN_T deleted=$DEL_T errors=$ERR_TOTAL"

if $APPLY; then
  base=$(basename "$BASE_DIR")
  send_metric "backup.cleanup.deleted[$base]" "$DEL_T"
  send_metric "backup.cleanup.kept[$base]" "$KEPT_T"
  send_metric "backup.cleanup.errors[$base]" "$ERR_TOTAL"
  send_metric "backup.cleanup.lastrun[$base]" "$(date +%s)"
fi

$APPLY || log "💡 Это тест. Реальное удаление: $0 --apply"
(( ERR_TOTAL > 0 )) && exit 2
exit 0
