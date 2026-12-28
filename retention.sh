#!/usr/bin/env bash
#
# retention.sh - 시간 기반 로그 보존 정책 (하루 1회 cron 실행)
#
#   7일 이상 지난 로그   -> gzip 압축 후 아카이브로 이동
#   30일 이상 지난 *.gz  -> 삭제
#
# 'N일 이상'은 find 에서 -mtime +(N-1) 이다. (-mtime +7 은 8일 이상을 뜻한다)

set -u -o pipefail
export PATH=/usr/sbin:/usr/bin:/sbin:/bin LC_ALL=C
umask 007

LOG_DIR=${AGENT_LOG_DIR:-/var/log/agent-app}
ARCHIVE_DIR=${AGENT_ARCHIVE_DIR:-/var/log/monitor/agent-app/archive}
readonly COMPRESS_DAYS=7 DELETE_DAYS=30
readonly CRON_OUT_MAX=10485760

errors=0
info() { echo "[INFO] $*"; }
warn() { echo "[WARNING] $*" >&2; errors=$((errors + 1)); }

if [[ ! -d $LOG_DIR ]]; then warn "log directory not found: $LOG_DIR"; exit 1; fi
if [[ ! -r $LOG_DIR || ! -w $LOG_DIR || ! -x $LOG_DIR ]]; then
    warn "no permission on log directory: $LOG_DIR"; exit 1
fi
if ! mkdir -p "$ARCHIVE_DIR" 2>/dev/null || [[ ! -w $ARCHIVE_DIR ]]; then
    warn "archive directory is not writable: $ARCHIVE_DIR"; exit 1
fi

# monitor.sh 의 로그 회전과 같은 잠금을 사용한다.
exec 9<"$LOG_DIR"
if ! flock -w 30 9; then warn "cannot acquire log lock"; exit 1; fi

# cron 콘솔 출력이 커지면 *.log 이름으로 떼어 내 아래 보존 정책을 타게 한다.
cron_out=$LOG_DIR/monitor.cron.out
if [[ -f $cron_out ]] && (( $(stat -c %s "$cron_out") >= CRON_OUT_MAX )); then
    mv "$cron_out" "$LOG_DIR/monitor-cron-$(date +%Y%m%d%H%M%S).log" || warn "cannot rotate $cron_out"
fi

# 1) 압축 + 이동: 회전 파일(monitor.log.1 ~ .9)도 대상에 포함한다.
archived=0
while IFS= read -r -d '' file; do
    stamp=$(date -r "$file" +%Y%m%d%H%M%S)
    target=$ARCHIVE_DIR/${file##*/}-$stamp.gz
    if [[ -e $target ]]; then warn "already archived, skipped: $target"; continue; fi
    # 임시 파일로 완성한 뒤 이름을 바꿔, 중단돼도 원본을 잃지 않게 한다.
    if gzip -c -- "$file" > "$target.tmp" && touch -r "$file" "$target.tmp" \
        && mv "$target.tmp" "$target" && rm -f -- "$file"; then
        info "archived: $file -> $target"
        archived=$((archived + 1))
    else
        rm -f "$target.tmp"
        warn "failed to archive: $file"
    fi
done < <(find "$LOG_DIR" -maxdepth 1 -type f \( -name '*.log' -o -name '*.log.[0-9]' \) \
              -mtime "+$((COMPRESS_DAYS - 1))" -print0)
info "compressed files: $archived"

# 2) 삭제: 압축본은 원본의 수정 시각을 유지하므로 '마지막 기록 후 30일' 기준이다.
deleted=0
while IFS= read -r -d '' file; do
    if rm -f -- "$file"; then
        info "deleted: $file"
        deleted=$((deleted + 1))
    else
        warn "failed to delete: $file"
    fi
done < <(find "$ARCHIVE_DIR" -maxdepth 1 -type f -name '*.gz' \
              -mtime "+$((DELETE_DAYS - 1))" -print0)
info "deleted archives: $deleted"

(( errors == 0 ))
