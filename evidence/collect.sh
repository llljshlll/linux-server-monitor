#!/usr/bin/env bash
#
# collect.sh <09> - VM 안에서 root 로 실행. 명령과 실제 출력을 그대로 찍는다.

set -u
cd /root

# run <사용자> <명령>: 프롬프트와 명령을 보여 주고 그 사용자로 실행
run() {
    local mark='$'; [[ $1 == root ]] && mark='#'
    printf '%s@%s:~%s %s\n' "$1" "$(hostname)" "$mark" "$2"
    if [[ $1 == root ]]; then bash -c "$2" 2>&1; else sudo -iu "$1" bash -c "$2" 2>&1; fi
    echo
}
note() { echo "## $*"; }

case ${1:-} in
09)
    note "monitor.sh 의 용량 설정"
    run agent-admin 'grep -nE "^(MAX_BYTES|readonly MAX_FILES)" $AGENT_HOME/bin/monitor.sh'
    note "실제 로그를 건드리지 않도록 임시 디렉토리에서 시험 (기본값 10MB 그대로)"
    D=/tmp/rotate-test
    sudo -u agent-admin mkdir "$D"
    run agent-admin "truncate -s 10485760 $D/monitor.log; ls -l $D"
    run agent-admin "AGENT_LOG_DIR=$D \$AGENT_HOME/bin/monitor.sh > /dev/null; ls -l $D"
    note "기준을 1바이트로 낮춰 매번 회전시키며 12회 더 실행: 10개를 넘지 않는다"
    run agent-admin "export AGENT_LOG_DIR=$D MONITOR_MAX_BYTES=1 MONITOR_CPU_INTERVAL=0.1; for i in {1..12}; do \$AGENT_HOME/bin/monitor.sh > /dev/null; done; ls $D; ls $D | wc -l"
    rm -rf "$D"
    ;;
*) echo "usage: collect.sh 09" >&2; exit 1 ;;
esac
