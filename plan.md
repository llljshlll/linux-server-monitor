# Linux 서버 운영·관제 구현 지침서 (plan.md)

`linux-server-monitor/mission.md`를 그대로 반영한 수행 계획이다. 이 미션의 산출물은 **(1) 요구사항 수행 내역서 1개**와 **(2) `monitor.sh` 소스코드**이며, 자동화 스크립트는 **Bash로만** 작성한다(Python 등으로 대체 금지).

---

## 1. 산출물 (mission §2)

| 산출물 | 내용 |
|---|---|
| 요구사항 수행 내역서 (문서 1개) | 설정/명령어 기록 + 아래 필수 증거 8종 |
| `monitor.sh` | 시스템 상태 수집 및 로깅 스크립트 (Bash) |

필수 증거 자료 체크리스트(수행 내역서에 각각 항목으로 포함):

1. SSH 포트 변경(20022) 및 Root 원격 접속 차단 설정 확인
2. 방화벽(UFW 또는 firewalld) 활성화 + **20022/tcp, 15034/tcp만** 허용 확인
3. 계정/그룹(agent-admin/dev/test, agent-common/core) 생성 확인
4. 디렉토리 구조 및 권한(ACL 포함) 확인
5. 앱 Boot Sequence 5단계 `[OK]` 및 `Agent READY` 확인
6. `monitor.sh` 실행 결과(프로세스/포트/리소스/경고)
7. `/var/log/agent-app/monitor.log` 누적 기록(최근 라인)
8. crontab 매분 실행 등록 및 자동 실행 확인(1분 후 로그 증가)

환경: Ubuntu 22.04 LTS 또는 동등 리눅스(이전 미션의 컨테이너/VM 권장). 제공 데이터: `agent-app.zip` (`agent-app-linux-x86` / `agent-app-linux-arm64`).

---

## 2. 해석이 갈리는 지점과 결정

| 지점 | 미션 원문 | 결정 |
|---|---|---|
| CPU/MEM의 측정 대상 | "CPU 사용률(%)", "메모리 사용률(%)" (대상 미명시) | **시스템 전체** 사용률로 측정(DISK도 시스템 지표). 로그의 `PID:`는 에이전트 앱 PID. 수행 내역서에 이 결정을 명시 |
| 임계값 | CPU > 20%, MEM > 10%, DISK > 80% | 경계 포함 여부는 "초과(>)"만 경고. 스크립트 상단 상수로 정의 |
| 로그 "10MB/10개" | 최대 10MB, 10개 파일 유지 | `monitor.log` + `monitor.log.1` ~ `.9` = **총 10개**, 각 10MB 도달 시 회전. 수행 내역서에 해석 명시 |
| 앱 프로세스명 | `agent_app.py`(또는 제공 파일명) | 제공 파일은 바이너리(`agent-app-linux-*`)이므로 실제 실행 후 `ps`로 프로세스명을 확인하고 `PROCESS_NAME` 변수로 설정 |
| 환경 변수 위치 | 값만 지정 | 로그인 셸용(`~/.bashrc`/`~/.profile`) + **cron은 이 파일을 읽지 않으므로** crontab 상단에도 정의, `monitor.sh`는 `${VAR:-기본값}` 로 방어 |
| 방화벽 점검 권한 | 비활성이면 `[WARNING]`, 종료하지 않음 | `ufw status`는 root 권한이 필요. 일반 계정 cron에서 실행되므로 sudoers에 `ufw status` 한 줄만 NOPASSWD 허용(최소 sudo)하고, 불가 시 상태 "확인 불가"를 `[WARNING]`으로 출력 |
| 앱 실행 방식 | 일반 계정, 종료는 Ctrl+C | 앱은 `agent-admin`으로 실행. `monitor.sh` 검증을 위해 별도 터미널/`tmux`/`nohup`으로 백그라운드 유지 |
| 키 파일 줄바꿈 | 내용 `agent_api_key_test` (1줄) | `echo`로 개행 포함 생성이 기본. Boot 3단계가 실패하면 `printf %s`(개행 없음)로 재생성해 비교하고 기록 |

---

## 3. 목표 상태 (최종 구성)

```
계정  : agent-admin (cron 실행자, 앱 실행)  agent-dev (monitor.sh 작성자)  agent-test (QA)
그룹  : agent-common = {admin, dev, test}   agent-core = {admin, dev}

$AGENT_HOME  (예: /home/agent-admin/agent-app)
├── upload_files/   group=agent-common  rw   (core 정책 대상 아님)
├── api_keys/       group=agent-core    rw   (그 외 접근 불가)
│   └── t_secret.key   내용: agent_api_key_test
└── bin/
    └── monitor.sh  owner=agent-dev group=agent-core mode=750

/var/log/agent-app/  group=agent-core rw (그 외 접근 불가)
└── monitor.log

포트: SSH 20022/tcp, APP 15034/tcp 만 인바운드 허용
```

---

## 4. 단계별 수행 (명령은 수행 내역서에 그대로 기록)

> 원격 서버라면 **현재 세션을 끊지 않고** 새 포트에 접속 성공을 확인한 뒤에만 22번을 닫는다. 방화벽은 **허용 규칙을 먼저 추가한 뒤 enable**.

### Step 1. 환경 점검
- `cat /etc/os-release`, `uname -m`(x86_64 / aarch64 → 앱 바이너리 선택), `whoami`, `sudo -v`.

### Step 2. SSH 설정 (증거 1)
1. `sudo cp /etc/ssh/sshd_config /etc/ssh/sshd_config.bak`
2. `/etc/ssh/sshd_config`에 `Port 20022`, `PermitRootLogin no`.
3. Ubuntu 22.04는 `sshd_config.d/*.conf`가 먼저 include되어 **먼저 읽은 값이 우선**한다. 덮어쓰는 조각이 없는지 `grep -r -E "^(Port|PermitRootLogin)" /etc/ssh/sshd_config /etc/ssh/sshd_config.d/`.
4. 문법 검사 `sudo sshd -t` → 재시작 `sudo systemctl restart ssh` (systemd 없는 컨테이너는 `sudo service ssh restart`).
5. **증거**: `sudo sshd -T | grep -E "^(port|permitrootlogin)"`, `sudo ss -tulnp | grep sshd`(20022 LISTEN), 새 포트 접속 `ssh -p 20022 <user>@<host>` 성공, root 접속 거부.

### Step 3. 방화벽 (증거 2) — UFW 또는 firewalld 중 하나
UFW 예:
```
sudo ufw default deny incoming
sudo ufw default allow outgoing
sudo ufw allow 20022/tcp
sudo ufw allow 15034/tcp
sudo ufw enable
sudo ufw status verbose     # 증거: 두 포트만 ALLOW
```
기존 22/OpenSSH 허용 규칙이 있으면 삭제하고 최종 목록에 두 포트만 남긴다. firewalld를 택하면 `firewall-cmd --permanent --add-port=20022/tcp --add-port=15034/tcp`, `--remove-service=ssh`, `--reload`, `--list-all`. 컨테이너에서 커널 권한이 없어 UFW가 동작하지 않으면 그 사실과 대안을 내역서에 기록한다(미션은 VM/컨테이너 환경을 허용하므로 가능한 환경을 선택).

### Step 4. 계정/그룹 (증거 3)
```
sudo groupadd agent-common
sudo groupadd agent-core
sudo useradd -m -s /bin/bash agent-admin
sudo useradd -m -s /bin/bash agent-dev
sudo useradd -m -s /bin/bash agent-test
sudo usermod -aG agent-common,agent-core agent-admin
sudo usermod -aG agent-common,agent-core agent-dev
sudo usermod -aG agent-common            agent-test
sudo passwd agent-admin   # dev, test 도 동일
```
**증거**: `id agent-admin`, `id agent-dev`, `id agent-test`, `getent group agent-common agent-core`.

### Step 5. 디렉토리·권한·ACL (증거 4)
```
export AGENT_HOME=/home/agent-admin/agent-app
sudo mkdir -p $AGENT_HOME/{upload_files,api_keys,bin} /var/log/agent-app
sudo chown -R agent-admin:agent-admin $AGENT_HOME
sudo chgrp agent-common $AGENT_HOME/upload_files && sudo chmod 2770 $AGENT_HOME/upload_files
sudo chgrp agent-core   $AGENT_HOME/api_keys     && sudo chmod 2770 $AGENT_HOME/api_keys
sudo chown agent-admin:agent-core /var/log/agent-app && sudo chmod 2770 /var/log/agent-app
```
- **홈 디렉토리 통과 권한 문제**: Ubuntu의 `/home/agent-admin`은 기본 750이라 `agent-dev`/`agent-test`가 하위 경로로 진입하지 못한다. 목록 열람 권한 없이 통과만 허용:
  `sudo setfacl -m g:agent-core:x /home/agent-admin`, `sudo setfacl -m g:agent-common:x /home/agent-admin`, 필요 시 `$AGENT_HOME`도 동일(`x`만).
- **기본 ACL**: cron이 만든 로그가 umask 022로 그룹 쓰기 불가가 되는 것을 막기 위해 `sudo setfacl -d -m g:agent-core:rw /var/log/agent-app` (또는 스크립트에서 `umask 007`).
- `api_keys`와 `/var/log/agent-app`에는 `agent-common` 전용 사용자(agent-test)가 접근하지 못해야 한다.
- **증거**: `ls -ld`, `ls -l`, `getfacl`, 그리고 **접근 테스트**:
  `sudo -u agent-test ls $AGENT_HOME/api_keys`(거부), `sudo -u agent-test touch $AGENT_HOME/upload_files/x`(성공), `sudo -u agent-dev ls /var/log/agent-app`(성공).
  setgid(2770) 비트로 새 파일이 그룹을 상속하는 것도 확인.

### Step 6. 환경 변수와 키 파일
`~/.bashrc`(agent-admin)와 crontab 상단에 동일 값을 둔다:
```
AGENT_HOME=/home/agent-admin/agent-app
AGENT_PORT=15034
AGENT_UPLOAD_DIR=$AGENT_HOME/upload_files
AGENT_KEY_PATH=$AGENT_HOME/api_keys/t_secret.key
AGENT_LOG_DIR=/var/log/agent-app
```
키 파일: `echo "agent_api_key_test" > $AGENT_KEY_PATH`, 소유 `agent-admin:agent-core`, 모드 `640`. 검증: `env | grep AGENT_`, `cat $AGENT_KEY_PATH`.
> 주의: crontab의 `VAR=$OTHER` 형태는 변수 치환이 되지 않으므로 값을 **전개된 문자열로** 쓴다.

### Step 7. 앱 실행 (증거 5)
1. `unzip agent-app.zip`, 아키텍처에 맞는 바이너리를 `$AGENT_HOME`에 두고 `chmod +x`.
2. **일반 계정(agent-admin)** 으로 실행 (루트 금지). 15034가 비어 있어야 Boot 4단계 통과.
3. 성공 기준: 5단계 `[OK]` 모두 + `Agent READY` + `ss -tlnp | grep 15034`가 `0.0.0.0:15034 LISTEN`.
4. 실패 시 어느 단계 메시지인지 읽고 환경 변수/권한/키 파일/포트 점유/로그 쓰기 권한을 순서대로 확인.
5. 이후 `monitor.sh` 검증을 위해 백그라운드 유지(`tmux`/`nohup`). 종료는 Ctrl+C. **증거**: Boot 출력 전체와 `ps -ef | grep agent-app`로 확인한 실제 프로세스명.

### Step 8. monitor.sh 구현 (증거 6, 7)
위치/권한: `$AGENT_HOME/bin/monitor.sh`, 작성자 `agent-dev`, `chown agent-dev:agent-core`, `chmod 750`. `bin/`도 `agent-core`가 통과 가능해야 한다. cron 실행 계정 `agent-admin`이 그룹으로 읽고 실행 가능한지 `sudo -u agent-admin test -x ...`로 확인.

스크립트 흐름(함수 단위로 분리):

```
#!/usr/bin/env bash
set -u -o pipefail
# 설정 (환경 변수 우선, 기본값 폴백)
AGENT_PORT=${AGENT_PORT:-15034}
LOG_DIR=${AGENT_LOG_DIR:-/var/log/agent-app}
LOG_FILE=$LOG_DIR/monitor.log
PROCESS_NAME=${PROCESS_NAME:-agent_app.py}   # 실제 이름으로 교정
CPU_WARN=20  MEM_WARN=10  DISK_WARN=80
MAX_BYTES=${MONITOR_MAX_BYTES:-10485760}  MAX_FILES=10

1) check_process   : pgrep -f 로 PID 획득, 없으면 [ERROR] 출력 후 exit 1
2) check_port      : ss -ltn 에서 :$AGENT_PORT LISTEN 확인, 아니면 exit 1
3) check_firewall  : 활성 아니면 [WARNING] 출력 (종료하지 않음)
4) collect_cpu/mem/disk
5) 임계값 경고      : [WARNING] ... (종료하지 않음)
6) rotate_log      : 크기 >= MAX_BYTES 이면 회전
7) append_log      : [YYYY-MM-DD HH:MM:SS] PID:<pid> CPU:<x>% MEM:<y>% DISK_USED:<z>%
8) 콘솔 출력 (mission 예시 구획: HEALTH CHECK / RESOURCE MONITORING / WARNING / [INFO] Log appended)
```

구현 포인트:
- **CPU**: `/proc/stat` 첫 줄을 1초 간격으로 두 번 읽어 `100 × (Δtotal − Δ(idle+iowait)) / Δtotal` (또는 `top -bn2 -d1`의 두 번째 샘플). 1회 샘플은 부팅 후 평균이라 부정확하다.
- **MEM**: `/proc/meminfo`의 `(MemTotal − MemAvailable) / MemTotal × 100`.
- **DISK**: `df -P / | awk 'NR==2 {gsub("%","",$5); print $5}'` (Root partition의 Used %).
- **부동소수 비교**는 bash 산술이 안 되므로 `awk -v a="$cpu" -v t="$CPU_WARN" 'BEGIN{exit !(a>t)}'`.
- **프로세스 매칭**: `pgrep -f` 결과에 스크립트 자신이나 셸이 섞이지 않는지 확인(PID가 실제 앱인지 `ps -p`로 재확인).
- **방화벽**: `sudo -n ufw status 2>/dev/null | grep -q "Status: active"`; 권한 문제로 판단 불가면 `/etc/ufw/ufw.conf`의 `ENABLED=yes`로 보조 판단하고 `[WARNING] firewall status unknown`처럼 불확실성을 드러낸다. firewalld는 `firewall-cmd --state`.
- **로그 회전**(자체 구현, logrotate 대신 결정적 동작):
  `monitor.log` 크기 ≥ `MAX_BYTES` → `.9` 삭제 → `.8→.9 … .1→.2` → `monitor.log→.1` → 새 `monitor.log` 생성(권한 유지). 테스트는 `MONITOR_MAX_BYTES=1024`로 낮춰 파일이 10개를 넘지 않는지 확인.
- **로그 포맷 엄수**: `date '+%Y-%m-%d %H:%M:%S'`, 소수점 한 자리(`printf '%.1f'`).
- 종료 코드: Health Check 실패만 `exit 1`, 경고는 계속 진행.
- 통계 출력(mission 콘솔 예시의 STATISTICS REPORT)은 로그를 `awk`로 집계하는 함수로 추가해도 좋다(필수는 아님, 보너스 `report.sh`와 로직 공유 가능).

검증: 수동 실행 → 정상 / 앱 종료 후 실행(프로세스 exit 1) / 포트 닫힌 상태 exit 1 / 방화벽 off 시 `[WARNING]` + 계속 진행 / 임계값을 일시적으로 낮춰 경고 출력 확인.
**증거**: 정상·경고·실패 실행 출력, `tail -n 5 /var/log/agent-app/monitor.log`.

### Step 9. cron 등록 (증거 8)
- `agent-admin`으로 `crontab -e`:
```
AGENT_HOME=/home/agent-admin/agent-app
AGENT_LOG_DIR=/var/log/agent-app
AGENT_PORT=15034
* * * * * /home/agent-admin/agent-app/bin/monitor.sh >> /var/log/agent-app/monitor.cron.out 2>&1
```
  (stdout을 `monitor.log` 자체에 리다이렉트하면 로그 포맷이 깨지므로 별도 파일로.)
- cron 데몬 동작 확인(`systemctl status cron` 또는 컨테이너에서는 `service cron start`).
- **증거**: `crontab -l`, 등록 직후 `wc -l monitor.log` → 1~2분 후 다시 `wc -l`(증가), `tail`로 새 라인의 분 단위 타임스탬프. cron에서 안 돌면 PATH/환경/권한(그룹 반영은 **새 로그인 세션**에서 적용)을 점검하고 그 과정을 기록.

### Step 10. 수행 내역서 작성
권장 구성(`docs/` 또는 루트의 1개 문서):
1. 개요(환경, 날짜, 결정 사항 §2)
2. 단계별 설정 기록(Step 2~9의 명령과 출력)
3. 필수 증거 체크리스트 8종(항목별 명령 출력 또는 스크린샷 첨부)
4. `monitor.sh` 전체 소스(또는 파일 링크)
5. 트러블슈팅 메모(겪은 오류와 해결)
6. 학습 목표 자기 점검: SSH 포트 변경·Root 차단의 보안 이유, 방화벽 최소 허용, 공유/보안 디렉토리 분리, 환경 변수로 환경 고정, 로그 기반 추적, 로그 보존 정책 필요성

---

## 5. 요구사항 대응 체크리스트

**보안/네트워크**
- [ ] SSH 포트 20022, `PermitRootLogin no` (설정 파일 + `sshd -T` + `ss`)
- [ ] 방화벽 활성, 인바운드 TCP 20022/15034만 허용

**계정/권한**
- [ ] agent-admin / agent-dev / agent-test 생성
- [ ] agent-common = admin, dev, test / agent-core = admin, dev
- [ ] `upload_files`: group agent-common, R/W
- [ ] `api_keys`, `/var/log/agent-app`: group agent-core ONLY, R/W (test 계정 접근 거부 증명)

**앱 실행**
- [ ] 환경 변수 5종 설정
- [ ] 키 파일 내용 `agent_api_key_test`
- [ ] 일반 계정 실행, Boot 5단계 `[OK]` + `Agent READY`, `0.0.0.0:15034` LISTEN

**monitor.sh**
- [ ] 경로 `$AGENT_HOME/bin/monitor.sh`, owner agent-dev, group agent-core, 750
- [ ] agent-admin(cron)이 실행 가능
- [ ] 프로세스/포트 비정상 시 `exit 1`
- [ ] 방화벽 비활성 `[WARNING]`(비종료)
- [ ] CPU·MEM·DISK(Root Used %) 수집
- [ ] CPU>20, MEM>10, DISK>80 `[WARNING]`(비종료)
- [ ] 로그 `/var/log/agent-app/monitor.log`, 포맷 `[YYYY-MM-DD HH:MM:SS] PID:... CPU:..% MEM:..% DISK_USED:..%`
- [ ] 10MB/10개 로그 관리 동작 확인

**cron**
- [ ] agent-admin crontab 매분 실행
- [ ] 1~2분 내 로그 라인 증가 확인

**제약**
- [ ] 스크립트는 Bash만 사용(`awk`/`sed` 등 쉘 도구는 사용 가능, Python 호출 없음)
- [ ] sudo는 필요한 곳에서만

---

## 6. 권장 파일 구성

```
linux-server-monitor/
├── monitor.sh                 # 제출 소스코드
├── report.sh                  # 보너스 1 (선택)
├── retention.sh               # 보너스 2 (선택)
├── docs/
│   └── 요구사항-수행-내역서.md   # 제출 문서 (증거 첨부 포함)
└── evidence/                  # 스크린샷/출력 텍스트
```

---

## 7. 보너스 (선택)

**보너스 1 — `report.sh`**: `monitor.log`를 `awk`로 파싱해 CPU/MEM/DISK의 평균·최대·최소와 샘플 수를 mission의 STATISTICS REPORT 형식으로 출력. 최대/최소는 발생 시각을 함께. (선택) 시작/종료 시각을 인자로 받아 해당 구간만 분석(타임스탬프가 `YYYY-MM-DD HH:MM:SS` 사전순 비교 가능하다는 점 이용). 로그가 비었거나 구간에 데이터가 없을 때 안전 종료.

**보너스 2 — 시간 기반 보존 정책** (`retention.sh`, 별도 cron 또는 일 1회):
1. `/var/log/agent-app/*.log` 중 7일 이상(`find -mtime +7`) 경과 파일을 `gzip`으로 압축.
2. 압축본을 `/var/log/monitor/agent-app/archive/`로 이동.
3. 같은 경로의 `*.gz` 중 30일 이상 경과(`-mtime +30`)한 파일 삭제.
4. 예외 처리: 디렉토리 없음(`mkdir -p` 또는 경고 후 종료), 권한 부족, 대상 0개 → 안전 종료/경고, 실행 중 활성 `monitor.log`는 수정 시각상 7일 미만이라 제외됨을 확인.
   - 참고: 본 계획의 회전 파일명(`monitor.log.N`)은 `*.log` 패턴에 걸리지 않으므로, 보너스를 구현한다면 패턴을 `monitor.log.*`까지 포함하도록 조정하거나 회전 파일명을 `monitor.N.log`로 바꾸고 이를 문서에 기록한다.

---

## 8. 흔한 실수

- 방화벽을 enable한 뒤에 허용 규칙을 추가해 SSH 세션이 끊김.
- `sshd_config.d`의 조각 파일이 `Port`/`PermitRootLogin` 값을 덮어씀 → `sshd -T`로 **실효값**을 확인.
- 홈 디렉토리 통과 권한(ACL 또는 그룹)을 빠뜨려 agent-dev가 `bin/`·`api_keys/`에 못 들어감.
- cron은 사용자 셸 설정(`.bashrc`)을 읽지 않음 → 환경 변수 누락, PATH 부족(`ss`, `pgrep` 절대경로 또는 `PATH=` 지정).
- 그룹 추가 직후 기존 세션에는 반영되지 않음 → 재로그인 또는 `sudo -u`로 검증.
- `monitor.sh`가 `exit 1`로 끝나는 것을 cron이 조용히 삼킴 → 별도 `monitor.cron.out`로 stdout/stderr를 남긴다.
- 로그를 `monitor.log`에 직접 `>>` 리다이렉트해 포맷이 섞임.
- bash에서 소수 비교를 `[ ]`로 시도(정수만 가능).
