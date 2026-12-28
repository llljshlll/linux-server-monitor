#!/usr/bin/env bash
#
# report.sh - monitor.log 요약 (평균/최대/최소/샘플 수)
#
# 사용법: report.sh [시작] [종료]
#   시각 형식: "YYYY-MM-DD HH:MM:SS" 또는 "YYYY-MM-DD" (양 끝 포함)
#   예) report.sh "2026-02-25 13:00:00" "2026-02-25 14:00:00"
# 회전된 파일(monitor.log.N)은 제외하고 현재 monitor.log 만 분석한다.

set -u -o pipefail
export LC_ALL=C

LOG_FILE=${AGENT_LOG_DIR:-/var/log/agent-app}/monitor.log

die() { echo "[ERROR] $1" >&2; exit 1; }

check_time() {
    [[ $1 =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}(\ [0-9]{2}:[0-9]{2}:[0-9]{2})?$ ]] \
        && date -d "$1" >/dev/null 2>&1 || die "invalid time: '$1' (YYYY-MM-DD [HH:MM:SS])"
}

(( $# <= 2 )) || die "usage: report.sh [start] [end]"
START=${1:-} END=${2:-}
if [[ -n $START ]]; then check_time "$START"; fi
if [[ -n $END ]]; then
    check_time "$END"
    if (( ${#END} == 10 )); then END+=" 23:59:59"; fi
fi
[[ -r $LOG_FILE ]] || die "cannot read $LOG_FILE"

# 타임스탬프는 사전순 비교가 곧 시간순 비교다.
awk -v start="$START" -v end="$END" '
function add(k, v) {
    sum[k] += v
    if (n == 1 || v > max[k]) { max[k] = v; max_at[k] = ts }
    if (n == 1 || v < min[k]) { min[k] = v; min_at[k] = ts }
}
function show(k) {
    printf "[%s]\n", k
    printf "Average : %.1f%%\n", sum[k] / n
    printf "Maximum : %.1f%% at %s\n", max[k], max_at[k]
    printf "Minimum : %.1f%% at %s\n", min[k], min_at[k]
}
/^\[[0-9-]+ [0-9:]+\] PID:[0-9]+ CPU:[0-9.]+% MEM:[0-9.]+% DISK_USED:[0-9.]+%$/ {
    ts = substr($0, 2, 19)
    if (start != "" && ts < start) next
    if (end   != "" && ts > end)   next
    split($4, c, ":"); split($5, m, ":"); split($6, d, ":")
    n++
    add("CPU", c[2] + 0); add("Memory", m[2] + 0); add("Disk", d[2] + 0)
}
END {
    print "====== STATISTICS REPORT ======"
    if (n) { show("CPU"); show("Memory"); show("Disk") }
    print "[Samples]"
    printf "Data Points: %d samples\n", n
}' "$LOG_FILE"
