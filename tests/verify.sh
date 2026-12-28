#!/usr/bin/env bash
#
# verify.sh - 구성 후 동작 검증 (VM 에서 root 로 실행, 앱이 떠 있어야 함)
# 로그 회전 시험은 임시 디렉토리에서 하므로 실제 로그는 건드리지 않는다.
# 방화벽 경고 시험을 위해 UFW 를 잠시 껐다가 반드시 다시 켠다.

set -u
(( EUID == 0 )) || { echo "root 로 실행하세요" >&2; exit 1; }
cd /

H=/home/agent-admin/agent-app
M=$H/bin/monitor.sh
pass=0 fail=0
ok()   { echo "PASS  $1"; pass=$((pass + 1)); }
ng()   { echo "FAIL  $1"; fail=$((fail + 1)); }
t()    { local name=$1; shift; if "$@" >/dev/null 2>&1; then ok "$name"; else ng "$name"; fi; }
deny() { local name=$1; shift; if "$@" >/dev/null 2>&1; then ng "$name"; else ok "$name"; fi; }
eq()   { if [[ $2 == "$3" ]]; then ok "$1"; else ng "$1 (got '$2', want '$3')"; fi; }
as()   { local u=$1; shift; sudo -u "$u" "$@"; }
code() { "$@" >/dev/null 2>&1; echo $?; }

T=$(mktemp -d)
trap 'rm -rf "$T"; ufw --force enable >/dev/null' EXIT
chmod 755 "$T"
mkdir "$T/log"
chown agent-admin "$T/log"
L=$T/log/monitor.log

# --- 권한 ---
t    "test: upload_files 쓰기 가능"    as agent-test sh -c "echo x > $H/upload_files/.v"
t    "dev: test 가 만든 업로드 파일 수정" as agent-dev sh -c "echo y >> $H/upload_files/.v"
rm -f "$H/upload_files/.v"
deny "test: api_keys 접근 거부"        as agent-test ls "$H/api_keys"
deny "test: 로그 디렉토리 접근 거부"   as agent-test ls /var/log/agent-app
deny "test: monitor.sh 실행 거부"      as agent-test "$M"
t    "dev: 키 파일 읽기/쓰기 권한"     as agent-dev sh -c "test -r $H/api_keys/t_secret.key -a -w $H/api_keys/t_secret.key"
t    "dev: 로그 디렉토리 쓰기"         as agent-dev sh -c "touch /var/log/agent-app/.v && rm /var/log/agent-app/.v"
eq   "monitor.sh 소유/권한" "$(stat -c '%U:%G %a' "$M")" "agent-dev:agent-core 750"
deny "admin: ufw status 외 sudo 거부"  as agent-admin sudo -n ufw disable

# --- monitor.sh ---
mon() { as agent-admin env AGENT_LOG_DIR="$T/log" MONITOR_CPU_INTERVAL=0.1 "$@" "$M"; }
eq "정상 실행 exit 0"             "$(code mon)" 0
t  "로그 포맷" grep -Eqx '\[[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}\] PID:[0-9]+ CPU:[0-9]+\.[0-9]% MEM:[0-9]+\.[0-9]% DISK_USED:[0-9]+%' "$L"
port_pid=$(ss -H -ltnp "sport = :15034" | sed -E 's/.*pid=([0-9]+).*/\1/')
eq "로그 PID 는 포트를 연 프로세스" "$(sed -E 's/.*PID:([0-9]+).*/\1/' "$L")" "$port_pid"
eq "프로세스 없음 exit 1"         "$(code mon AGENT_PROCESS_NAME=no_such_app)" 1
eq "포트 닫힘 exit 1"             "$(code mon AGENT_PORT=15999)" 1
eq "실패 시 로그를 남기지 않음"   "$(wc -l < "$L")" 1
eq "로그 디렉토리 없음 exit 2"    "$(code mon AGENT_LOG_DIR="$T/none")" 2

# 이름만 포함한 다른 프로세스(tail -f 앱 파일)를 앱으로 오인하지 않는지
touch "$T/decoy_app.py"
tail -f "$T/decoy_app.py" & decoy=$!
eq "이름만 같은 프로세스는 무시"  "$(code mon AGENT_PROCESS_NAME=decoy_app.py)" 1
kill "$decoy"; wait "$decoy" 2>/dev/null

ufw disable >/dev/null
out=$(mon); rc=$?
ufw --force enable >/dev/null
eq "방화벽 비활성 exit 0" "$rc" 0
t  "방화벽 비활성 경고" grep -q '^\[WARNING\] firewall (ufw) is inactive' <<<"$out"

# --- 회전: 기본 10MB, 최대 10개 ---
truncate -s 10485759 "$L"; mon >/dev/null
eq "10MB 미만이면 회전 안 함" "$(ls "$T/log" | wc -l)" 1
mon >/dev/null
eq "10MB 이상이면 회전" "$(ls "$T/log" | wc -l),$(wc -l < "$L")" "2,1"
rm -f "$T"/log/*
for i in $(seq 13); do mon MONITOR_MAX_BYTES=1 >/dev/null; done
eq "13회 회전해도 10개 유지" "$(ls "$T/log" | wc -l)" 10
t  "가장 오래된 파일은 monitor.log.9" test -f "$L.9"
rm -f "$T"/log/*

echo "---- PASS: $pass  FAIL: $fail"
(( fail == 0 ))
