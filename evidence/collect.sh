#!/usr/bin/env bash
#
# collect.sh <01~08> - VM 안에서 root 로 실행. 명령과 실제 출력을 그대로 찍는다.

set -u
cd /root
H=/home/agent-admin/agent-app
LOG=/var/log/agent-app/monitor.log

# run <사용자> <명령>: 프롬프트와 명령을 보여 주고 그 사용자로 실행
run() {
    local mark='$'; [[ $1 == root ]] && mark='#'
    printf '%s@%s:~%s %s\n' "$1" "$(hostname)" "$mark" "$2"
    if [[ $1 == root ]]; then bash -c "$2" 2>&1; else sudo -iu "$1" bash -c "$2" 2>&1; fi
    echo
}
note() { echo "## $*"; }

case ${1:-} in
01)
    note "설정 파일과 실효값"
    run root "grep -nE '^(Port|PermitRootLogin|Include)' /etc/ssh/sshd_config; ls -A /etc/ssh/sshd_config.d"
    run root "sshd -T | grep -E '^(port|permitrootlogin) '"
    run root "ss -tulnp | grep sshd"
    # root 차단이 '키가 없어서'가 아님을 보이려고 두 계정에 같은 임시 키를 등록했다가 지운다.
    K=$(mktemp -d); ssh-keygen -q -t ed25519 -N '' -C evidence-temp -f "$K/id"
    for u in root agent-admin; do
        h=$(getent passwd "$u" | cut -d: -f6)
        install -d -o "$u" -g "$u" -m 700 "$h/.ssh"
        cat "$K/id.pub" >> "$h/.ssh/authorized_keys"
        chown "$u:$u" "$h/.ssh/authorized_keys"; chmod 600 "$h/.ssh/authorized_keys"
    done
    cat > "$K/config" <<CFG
Host server
  HostName 127.0.0.1
  IdentityFile $K/id
  BatchMode yes
  StrictHostKeyChecking no
  UserKnownHostsFile /dev/null
  LogLevel ERROR
CFG
    ln -s "$K/config" /root/ssh_test
    note "같은 임시 키를 agent-admin 과 root 에 등록한 뒤 접속 비교 (시험 후 키 삭제)"
    run root "ssh -F ssh_test -p 20022 agent-admin@server 'echo login ok: \$(whoami)'"
    run root "ssh -F ssh_test -p 20022 root@server whoami"
    run root "ssh -F ssh_test -p 22 agent-admin@server whoami"
    sed -i '/evidence-temp$/d' /root/.ssh/authorized_keys /home/agent-admin/.ssh/authorized_keys
    rm -rf "$K" /root/ssh_test
    ;;
02)
    run root "ufw status verbose"
    run root "ufw show added"
    ;;
03)
    for u in agent-admin agent-dev agent-test; do run root "id $u"; done
    run root "getent group agent-common agent-core"
    ;;
04)
    run root "ls -ld $H $H/* /var/log/agent-app"
    run root "ls -l $H/bin $H/api_keys"
    run root "getfacl -p /home/agent-admin $H $H/upload_files $H/api_keys /var/log/agent-app"
    note "접근 시험: agent-test 는 upload_files 만 가능, agent-core 는 보안 디렉토리도 가능"
    run agent-test "touch $H/upload_files/x && ls -l $H/upload_files/x && rm $H/upload_files/x"
    run agent-test "ls $H/api_keys"
    run agent-test "ls /var/log/agent-app"
    run agent-dev  "cat $H/api_keys/t_secret.key"
    run agent-dev  "ls /var/log/agent-app"
    ;;
05)
    pkill -u agent-admin -f "$H/agent[_-]app"; sleep 1
    run agent-admin 'env | grep ^AGENT_ | sort; ls -l $AGENT_KEY_PATH; cat $AGENT_KEY_PATH/secret.key'
    run agent-admin 'nohup $AGENT_HOME/$AGENT_PROCESS_NAME > $AGENT_HOME/agent_app.out 2>&1 < /dev/null & sleep 2; cat $AGENT_HOME/agent_app.out'
    run agent-admin 'ss -tlnp | grep 15034'
    run agent-admin 'ps -o user,pid,args -p $(pgrep -d, -u agent-admin -f "agent[_-]app/agent")'
    ;;
06)
    note "정상 실행"
    run agent-admin '$AGENT_HOME/bin/monitor.sh; echo "exit=$?"'
    note "CPU 부하를 만들어 임계값 경고 확인"
    n=$(( $(nproc) / 2 + 1 ))
    for (( i = 0; i < n; i++ )); do timeout 6 sha256sum /dev/zero & done 2>/dev/null
    sleep 1
    run agent-admin '$AGENT_HOME/bin/monitor.sh | sed "/STATISTICS/,/Data Points/d"; echo "exit=${PIPESTATUS[0]}"'
    wait
    note "방화벽을 잠시 끄고 경고 확인 (비종료), 직후 재활성화"
    ufw disable >/dev/null
    run agent-admin '$AGENT_HOME/bin/monitor.sh | grep -A1 "Checking firewall"; echo "exit=${PIPESTATUS[0]}"'
    ufw --force enable >/dev/null
    note "Health Check 실패: 없는 프로세스명 / 닫힌 포트를 지정"
    run agent-admin 'AGENT_PROCESS_NAME=no_such_app $AGENT_HOME/bin/monitor.sh; echo "exit=$?"'
    run agent-admin 'AGENT_PORT=15999 $AGENT_HOME/bin/monitor.sh; echo "exit=$?"'
    ;;
07)
    run agent-admin 'ls -l $AGENT_LOG_DIR'
    run agent-admin 'wc -l $AGENT_LOG_DIR/monitor.log; tail -n 10 $AGENT_LOG_DIR/monitor.log'
    ;;
08)
    crontab -u agent-admin -l > /home/agent-admin/agent.cron
    chown agent-admin: /home/agent-admin/agent.cron
    crontab -u agent-admin -r
    note "등록 전후 비교를 위해 crontab 을 비운 상태에서 시작"
    run agent-admin 'crontab -l; crontab ~/agent.cron; crontab -l'
    run root "systemctl is-active cron"
    run agent-admin "date '+%F %T'; wc -l $LOG; tail -n 2 $LOG"
    run agent-admin 'sleep 65'
    run agent-admin "date '+%F %T'; wc -l $LOG; tail -n 3 $LOG"
    run root "journalctl -t CRON --since '-2min' --no-pager -o cat | grep monitor.sh"
    rm -f /home/agent-admin/agent.cron
    ;;
*) echo "usage: collect.sh 01..08" >&2; exit 1 ;;
esac
