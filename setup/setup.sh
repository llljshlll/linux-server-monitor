#!/usr/bin/env bash
#
# setup.sh - Ubuntu 22.04 서버 구성 (root 로 실행, 여러 번 실행해도 안전)
# 사용법: sudo bash setup/setup.sh
# SSH 포트가 바뀌므로 원격 서버라면 기존 세션을 유지한 채 20022 접속을 먼저 확인할 것.

set -euo pipefail
(( EUID == 0 )) || { echo "root 로 실행하세요" >&2; exit 1; }

SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
ADMIN_HOME=/home/agent-admin
AGENT_HOME=$ADMIN_HOME/agent-app
LOG_DIR=/var/log/agent-app
ARCHIVE_DIR=/var/log/monitor/agent-app/archive

step() { echo "==> $*"; }

step "1. 패키지"
missing=()
for p in openssh-server ufw acl cron sudo; do
    dpkg -s "$p" >/dev/null 2>&1 || missing+=("$p")
done
if (( ${#missing[@]} )); then
    apt-get update -qq
    DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "${missing[@]}"
fi

step "2. 방화벽: 허용 규칙을 먼저 넣고 활성화"
ufw default deny incoming
ufw default allow outgoing
ufw allow 20022/tcp
ufw allow 15034/tcp
ufw --force enable

step "3. SSH: 포트 20022, root 로그인 차단"
CONF=/etc/ssh/sshd_config
[[ -f $CONF.bak ]] || cp -p "$CONF" "$CONF.bak"
sed -i -E 's/^#?Port .*/Port 20022/; s/^#?PermitRootLogin .*/PermitRootLogin no/' "$CONF"
sshd -t
# sshd_config.d 조각이 값을 덮어쓸 수 있으므로 실효값으로 확인한다.
effective=$(sshd -T)
grep -qx 'port 20022' <<<"$effective"
grep -qx 'permitrootlogin no' <<<"$effective"
systemctl restart ssh

step "4. 계정/그룹"
groupadd -f agent-common
groupadd -f agent-core
for u in agent-admin agent-dev agent-test; do
    id "$u" >/dev/null 2>&1 || useradd -m -s /bin/bash "$u"
done
usermod -aG agent-common,agent-core agent-admin
usermod -aG agent-common,agent-core agent-dev
usermod -aG agent-common agent-test

step "5. 디렉토리/권한/ACL"
install -d -o agent-admin -g agent-admin  -m 750  "$AGENT_HOME"
install -d -o agent-admin -g agent-common -m 2770 "$AGENT_HOME/upload_files"
install -d -o agent-admin -g agent-core   -m 2770 "$AGENT_HOME/api_keys" "$LOG_DIR"
install -d -o agent-dev   -g agent-core   -m 2750 "$AGENT_HOME/bin"
install -d -m 755 /var/log/monitor /var/log/monitor/agent-app
install -d -o agent-admin -g agent-core   -m 2770 "$ARCHIVE_DIR"
# 상위 디렉토리는 목록 열람 없이 통과(x)만 허용한다.
setfacl -m g:agent-common:x,g:agent-core:x "$ADMIN_HOME" "$AGENT_HOME"
# 기본 ACL: 누가 만든 파일이든 umask 와 무관하게 그룹이 R/W 가능하다.
setfacl -d -m u::rwx,g::rwx,g:agent-common:rwx,o::--- "$AGENT_HOME/upload_files"
setfacl -d -m u::rwx,g::rwx,g:agent-core:rwx,o::---   "$AGENT_HOME/api_keys" "$LOG_DIR" "$ARCHIVE_DIR"

step "6. 키 파일과 앱"
echo "agent_api_key_test" > "$AGENT_HOME/api_keys/t_secret.key"
chown agent-admin:agent-core "$AGENT_HOME/api_keys/t_secret.key"
chmod 660 "$AGENT_HOME/api_keys/t_secret.key"
# 제공 앱은 문서의 t_secret.key 가 아니라 secret.key 를 찾으므로 링크로 연결한다.
ln -sfn t_secret.key "$AGENT_HOME/api_keys/secret.key"
chown -h agent-admin:agent-core "$AGENT_HOME/api_keys/secret.key"
case $(uname -m) in
    x86_64)  APP=agent-app-linux-x86 ;;
    aarch64) APP=agent-app-linux-arm64 ;;
    *)       echo "지원하지 않는 아키텍처: $(uname -m)" >&2; exit 1 ;;
esac
install -o agent-admin -g agent-admin -m 750 "$SRC/app/agent-app/$APP" "$AGENT_HOME/$APP"
echo "    app: $APP"

step "7. 환경 변수"
# AGENT_KEY_PATH: 문서는 파일 경로지만 제공 앱은 api_keys 디렉토리여야 통과한다.
cat > "$ADMIN_HOME/.agent_env" <<ENV
export AGENT_HOME=$AGENT_HOME
export AGENT_PORT=15034
export AGENT_UPLOAD_DIR=$AGENT_HOME/upload_files
export AGENT_KEY_PATH=$AGENT_HOME/api_keys
export AGENT_LOG_DIR=$LOG_DIR
export AGENT_PROCESS_NAME=$APP
ENV
chown agent-admin:agent-admin "$ADMIN_HOME/.agent_env"
for f in .profile .bashrc; do
    grep -q '\.agent_env' "$ADMIN_HOME/$f" || sed -i '1i . "$HOME/.agent_env"' "$ADMIN_HOME/$f"
done

step "8. 스크립트 설치 (agent-dev:agent-core 750)"
for s in monitor.sh report.sh retention.sh; do
    install -o agent-dev -g agent-core -m 750 "$SRC/$s" "$AGENT_HOME/bin/$s"
done

step "9. sudoers: agent-core 에 'ufw status' 만 허용"
echo '%agent-core ALL=(root) NOPASSWD: /usr/sbin/ufw status' > /etc/sudoers.d/agent-monitor.tmp
chmod 440 /etc/sudoers.d/agent-monitor.tmp
visudo -cf /etc/sudoers.d/agent-monitor.tmp
mv /etc/sudoers.d/agent-monitor.tmp /etc/sudoers.d/agent-monitor

step "10. agent-admin crontab"
# crontab 은 \$VAR 를 치환하지 않으므로 전개된 값을 쓴다.
crontab -u agent-admin - <<CRON
AGENT_HOME=$AGENT_HOME
AGENT_PORT=15034
AGENT_LOG_DIR=$LOG_DIR
AGENT_PROCESS_NAME=$APP
* * * * * $AGENT_HOME/bin/monitor.sh >> $LOG_DIR/monitor.cron.out 2>&1
10 0 * * * $AGENT_HOME/bin/retention.sh >> $LOG_DIR/monitor.cron.out 2>&1
CRON
systemctl enable --now cron >/dev/null 2>&1

step "완료. 앱 실행: sudo -iu agent-admin 후 \$AGENT_HOME/$APP"
