#!/usr/bin/env bash
#
# monitor.sh - agent-app 상태 점검 및 시스템 리소스 로깅
#
# 종료 코드: 0 정상(경고 포함) / 1 Health Check 실패 / 2 로그 기록 등 내부 오류
# 환경 변수로 바꿀 수 있는 값은 아래 '설정' 참고.

set -u -o pipefail

# cron 은 PATH 가 짧고 셸 설정 파일을 읽지 않으므로 직접 고정한다.
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export LC_ALL=C
umask 007

# ---------- 설정 ----------
AGENT_PORT=${AGENT_PORT:-15034}
LOG_DIR=${AGENT_LOG_DIR:-/var/log/agent-app}
LOG_FILE=$LOG_DIR/monitor.log
case $(uname -m) in
    x86_64) default_app=agent-app-linux-x86 ;;
    *)      default_app=agent-app-linux-arm64 ;;
esac
PROCESS_NAME=${AGENT_PROCESS_NAME:-$default_app}

readonly CPU_WARN=20 MEM_WARN=10 DISK_WARN=80      # 초과(>)일 때만 경고
MAX_BYTES=${MONITOR_MAX_BYTES:-10485760}           # 10MB
readonly MAX_FILES=10                              # monitor.log + .1 ~ .9
CPU_INTERVAL=${MONITOR_CPU_INTERVAL:-1}            # CPU 샘플 간격(초)

warn() { echo "[WARNING] $*"; }
die()  { echo "[ERROR] $2" >&2; exit "$1"; }

# ---------- Health Check ----------
# [1] Agent 앱 프로세스 존재 여부 검사: is_app, find_app_pid, check_process
# 'tail -f <앱 파일>' 처럼 이름만 포함한 프로세스를 앱으로 오인하지 않도록,
# 실행 파일 자체이거나 python 이 실행 중인 스크립트인 경우만 인정한다.
is_app() {
    local arg
    local -a argv=()
    mapfile -d '' -t argv 2>/dev/null < "/proc/$1/cmdline" || return 1
    (( ${#argv[@]} )) || return 1
    [[ ${argv[0]##*/} == "$PROCESS_NAME" ]] && return 0
    [[ ${argv[0]##*/} == python* ]] || return 1
    for arg in "${argv[@]:1}"; do
        [[ $arg == -* ]] && continue               # python 옵션(-u 등)은 건너뜀
        [[ ${arg##*/} == "$PROCESS_NAME" ]]
        return
    done
    return 1
}

# 제공 앱은 실행기(부모)와 실제 작업 프로세스(자식)로 뜬다.
# 포트를 열고 자원을 쓰는 쪽은 자식이므로, 부모도 앱인 PID 를 우선한다.
find_app_pid() {
    local pid ppid first=
    for pid in $(pgrep -f -- "$PROCESS_NAME"); do
        is_app "$pid" || continue
        first=${first:-$pid}
        ppid=$(awk '/^PPid:/{print $2}' "/proc/$pid/status" 2>/dev/null)
        if [[ -n $ppid ]] && is_app "$ppid"; then echo "$pid"; return 0; fi
    done
    [[ -n $first ]] && echo "$first"
}

# [1] 앱 PID 를 찾지 못하면 exit 1
check_process() {
    printf "Checking process '%s'... " "$PROCESS_NAME"
    if ! APP_PID=$(find_app_pid); then
        echo "[FAIL]"
        die 1 "process '$PROCESS_NAME' is not running"
    fi
    echo "[OK] (PID: $APP_PID)"
}

# [2] 15034번 포트 LISTEN 상태 검사: LISTEN 이 아니면 exit 1
check_port() {
    printf 'Checking port %s... ' "$AGENT_PORT"
    if [[ -z $(ss -H -ltn "sport = :$AGENT_PORT" 2>/dev/null) ]]; then
        echo "[FAIL]"
        die 1 "TCP port $AGENT_PORT is not in LISTEN state"
    fi
    echo "[OK]"
}

# ---------- 상태 점검 (경고만) ----------
# [3] 방화벽 활성화 여부 검사: 비활성이어도 경고만 하고 계속 진행
check_firewall() {
    local out
    printf 'Checking firewall... '
    if command -v ufw >/dev/null; then
        # sudoers 에서 'ufw status' 만 NOPASSWD 로 허용되어 있다.
        out=$(sudo -n ufw status 2>/dev/null)
        case $out in
            *"Status: active"*)   echo "[OK] (ufw active)"; return ;;
            *"Status: inactive"*) echo "[INACTIVE]"; warn "firewall (ufw) is inactive"; return ;;
        esac
    fi
    if command -v firewall-cmd >/dev/null; then
        out=$(firewall-cmd --state 2>&1)
        case $out in
            running)         echo "[OK] (firewalld running)"; return ;;
            *"not running"*) echo "[INACTIVE]"; warn "firewall (firewalld) is inactive"; return ;;
        esac
    fi
    echo "[UNKNOWN]"
    warn "firewall status unknown (not installed or no permission)"
}

# ---------- 자원 수집 (시스템 전체 기준) ----------
# [4] CPU, 메모리, 디스크 사용률 계산: collect_cpu, collect_mem, collect_disk
# 출력: "<total> <idle+iowait>"  (guest 값은 user 에 이미 포함되어 제외)
read_cpu() { awk '/^cpu /{ print $2+$3+$4+$5+$6+$7+$8+$9, $5+$6; exit }' /proc/stat; }

# [4] CPU: /proc/stat 을 간격을 두고 두 번 읽어 그 사이의 사용률을 계산
collect_cpu() {
    local first second
    first=$(read_cpu); sleep "$CPU_INTERVAL"; second=$(read_cpu)
    awk -v a="$first" -v b="$second" 'BEGIN {
        split(a, x); split(b, y)
        total = y[1]-x[1]; idle = y[2]-x[2]
        pct = total > 0 ? 100*(total-idle)/total : 0
        if (pct < 0) pct = 0
        printf "%.1f", pct
    }'
}

# [4] 메모리: (전체 - 사용 가능) / 전체
collect_mem() {
    awk '/^MemTotal:/{t=$2} /^MemAvailable:/{a=$2}
         END { if (!t) exit 1; printf "%.1f", 100*(t-a)/t }' /proc/meminfo
}

# [4] 디스크: 루트(/) 파티션의 사용률
collect_disk() { df -P / | awk 'NR==2 { sub("%", "", $5); print $5 }'; }

# [5] 임계값 초과 여부 판단 및 경고 출력 (종료하지 않음)
# bash 산술은 정수만 다루므로 소수 비교는 awk 로 한다.
check_threshold() {
    local name=$1 value=$2 limit=$3
    if awk -v v="$value" -v l="$limit" 'BEGIN { exit !(v > l) }'; then
        warn "$name threshold exceeded (${value}% > ${limit}%)"
    fi
}

# ---------- 로그 ----------
# [6] 기록 전 용량 관리 (logrotate 대신 직접 구현)
# monitor.log 와 .1 ~ .9 를 합쳐 최대 10개, 파일당 약 10MB 를 유지한다.
rotate_log() {
    local size i
    [[ -f $LOG_FILE ]] || return 0
    # 1) 기록 직전에 monitor.log 크기를 확인하고, 10MB 미만이면 그대로 둔다.
    size=$(stat -c %s "$LOG_FILE") || return 1
    (( size >= MAX_BYTES )) || return 0
    # 2) 10MB 이상이면 가장 오래된 monitor.log.9 를 삭제한다.
    rm -f "$LOG_FILE.$((MAX_FILES - 1))" || return 1
    # 3) .8 -> .9, ..., .1 -> .2 순서로 뒤에서부터 옮긴다.
    #    앞에서부터 옮기면 다음 번호의 파일을 덮어쓴다.
    for (( i = MAX_FILES - 2; i >= 1; i-- )); do
        if [[ -f $LOG_FILE.$i ]]; then
            mv -f "$LOG_FILE.$i" "$LOG_FILE.$((i + 1))" || return 1
        fi
    done
    # 4) monitor.log 를 .1 로 바꾼다. 새 monitor.log 는 append_log 가 기록하며 만든다.
    mv -f "$LOG_FILE" "$LOG_FILE.1"
}

# [6] 검사 결과를 로그 파일(monitor.log)에 한 줄 추가
append_log() {
    [[ -d $LOG_DIR && -w $LOG_DIR ]] || die 2 "log directory is not writable: $LOG_DIR"
    # cron 과 수동 실행이 겹쳐도 회전이 꼬이지 않도록 디렉토리에 잠금을 건다.
    exec 9<"$LOG_DIR" || die 2 "cannot open $LOG_DIR"
    flock -w 10 9 || die 2 "cannot acquire log lock"
    rotate_log || die 2 "log rotation failed"
    printf '[%s] PID:%s CPU:%s%% MEM:%s%% DISK_USED:%s%%\n' \
        "$(date '+%Y-%m-%d %H:%M:%S')" "$APP_PID" "$CPU" "$MEM" "$DISK" >> "$LOG_FILE" \
        || die 2 "cannot write $LOG_FILE"
    exec 9<&-
}

main() {
    [[ $MAX_BYTES =~ ^[1-9][0-9]*$ ]] || die 2 "MONITOR_MAX_BYTES must be a positive integer"

    echo "====== SYSTEM MONITOR RESULT ======"
    echo
    echo "[HEALTH CHECK]"
    check_process      # [1] 프로세스 검사
    check_port         # [2] 포트 검사
    check_firewall     # [3] 방화벽 검사

    # [4] 사용률 계산
    CPU=$(collect_cpu)   || die 2 "failed to collect CPU usage"
    MEM=$(collect_mem)   || die 2 "failed to collect memory usage"
    DISK=$(collect_disk) || die 2 "failed to collect disk usage"

    echo
    echo "[RESOURCE MONITORING]"
    echo "CPU Usage : ${CPU}%"
    echo "MEM Usage : ${MEM}%"
    echo "DISK Used : ${DISK}%"
    echo
    # [5] 임계값 판단 및 경고
    check_threshold CPU  "$CPU"  "$CPU_WARN"
    check_threshold MEM  "$MEM"  "$MEM_WARN"
    check_threshold DISK_USED "$DISK" "$DISK_WARN"

    append_log         # [6] 로그 파일에 추가

    echo
    echo "[INFO] Log appended: $LOG_FILE"
}

main "$@"
