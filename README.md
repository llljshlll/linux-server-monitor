# Linux 서버 구축과 모니터링 자동화

리눅스 서버에 보안과 권한을 설정하고 앱을 실행한 뒤, 앱과 서버의 상태를 매분 자동으로 기록하는 미션입니다.

장애가 났을 때 로그가 없으면 원인을 감으로 찾아야 합니다. 그래서 서버 상태를 **데이터로 남기는 것**이 핵심입니다.

## 목차

1. [미션에서 한 일](#1-미션에서-한-일)
2. [배경 지식](#2-배경-지식)
3. [수행 과정과 필수 증거](#3-수행-과정과-필수-증거)
4. [막혔던 부분과 해결](#4-막혔던-부분과-해결)
5. [배운 점](#5-배운-점)
6. [실행 방법](#6-실행-방법)

## 1. 미션에서 한 일

| 단계 | 내용 |
|---|---|
| 보안 | SSH 포트를 20022로 변경, root 원격 접속 차단, 방화벽으로 필요한 포트만 허용 |
| 권한 | 역할별 계정 3개와 그룹 2개를 만들고 공유 폴더와 보안 폴더 분리 |
| 앱 실행 | 제공된 agent 앱을 일반 계정으로 실행 |
| 관제 | `monitor.sh`로 앱과 서버 자원을 점검하고 로그로 기록 |
| 자동화 | cron으로 `monitor.sh`를 매분 실행 |

**환경**: Ubuntu 22.04 LTS (OrbStack), Bash

## 2. 배경 지식

### 서버와 클라이언트

**서버**는 네트워크로 다른 컴퓨터나 프로그램의 요청을 받아 서비스를 제공하는 컴퓨터 또는 프로그램입니다. 클라이언트가 요청하고 서버가 응답합니다.

예를 들어 내가 만든 AI 모델을 다른 사람도 쓰게 한다면 이렇게 동작합니다.

```
사용자가 이미지 전송 → 서버가 GPU로 AI 모델 실행 → 결과를 사용자에게 반환
```

여기서 모델을 실행하고 요청을 처리하는 컴퓨터가 서버입니다.

### 왜 리눅스인가

리눅스는 Windows나 macOS 같은 운영체제이고, 서버와 개발 환경에 널리 쓰입니다.

- 명령줄 도구가 풍부해 작업을 자동화하기 쉽다.
- 서버용 소프트웨어와 개발 도구가 많다.
- 사용자, 권한, 자원 관리 기능이 체계적이다.
- 오픈소스라서 필요에 맞게 구성하기 좋다.

맥북의 운영체제는 macOS라서, OrbStack으로 Ubuntu 가상 환경 `codyssey-monitor`를 만들어 진행했습니다.

### 방화벽, SSH 서버, 앱의 역할

외부 요청은 아래 순서로 처리됩니다.

```
              ┌─ 20022 → SSH 서버 → 계정 인증 → 서버 관리
외부 → 방화벽 ┼─ 15034 → agent 앱 → 앱의 요청 처리
              └─ 그 외 → 차단
```

| 구성 요소 | 하는 일 |
|---|---|
| 방화벽 | 해당 포트로 들어오는 연결을 허용할지 차단할지 판단 |
| SSH 서버 | 접속한 사용자가 유효한 리눅스 계정인지 인증 |
| 앱 | 자기 포트로 들어온 요청을 처리. 사용자 인증이 필요하면 앱이 직접 담당 |

방화벽은 연결을 통과시킬지만 정하고, **누구인지 확인하는 일은 SSH 서버나 앱이 합니다.**

## 3. 수행 과정과 필수 증거

> 스크린샷을 찍은 뒤 보너스 스크립트를 제거했습니다. 그래서 화면에 보이는 `STATISTICS REPORT`와 crontab의 `retention.sh`는 현재 코드에 없습니다.

### 3.1 SSH 포트 변경과 root 접속 차단

`/etc/ssh/sshd_config`에서 두 값을 바꾸고 SSH를 재시작했습니다.

```
Port 20022
PermitRootLogin no
```

- **포트 변경**: 기본 포트 22번을 노리는 자동 공격 시도를 줄입니다. 포트만 바꿔서는 충분하지 않아 root 차단과 함께 적용합니다.
- **root 차단**: root는 시스템 전체를 관리하는 최고 권한 계정입니다. 외부에서 root로 바로 로그인할 수 있으면, 인증 정보가 유출됐을 때 공격자가 즉시 서버 전체를 제어할 수 있습니다.

`sshd -T`로 실제 적용된 값을, `ss -tlnp`로 20022번에서 대기 중인 것을 확인했습니다.

![SSH 설정 확인](evidence/01-ssh.png)

| 명령어 | 설명 |
|---|---|
| `sshd -T` | SSH 서버에 실제 적용된 설정 출력 |
| `grep -i -e ...` | 그중 포트와 root 로그인 줄만 골라 보기 |
| `ss -tlnp` | 열려 있는 TCP 포트와 사용 중인 프로그램 보기 |

| 출력 | 해석 |
|---|---|
| `port 20022` | SSH 포트가 20022로 바뀜 |
| `permitrootlogin no` | root 로그인 차단됨 |
| `LISTEN ... 0.0.0.0:20022 ... sshd` | SSH 서버가 20022번에서 접속을 기다리는 중 |

### 3.2 방화벽 설정

UFW와 firewalld 중 Ubuntu에서 기본으로 쓰는 **UFW를 선택**했습니다. 들어오는 연결은 모두 막고 필요한 두 포트만 열었습니다. 접속이 끊기지 않도록 허용 규칙을 먼저 넣고 활성화했습니다.

```bash
ufw default deny incoming
ufw allow 20022/tcp     # SSH
ufw allow 15034/tcp     # agent 앱
ufw enable
```

![방화벽 확인](evidence/02-firewall.png)

| 명령어 | 설명 |
|---|---|
| `ufw status` | 방화벽이 켜져 있는지, 어떤 포트를 허용하는지 보기 |

| 출력 | 해석 |
|---|---|
| `Status: active` | 방화벽 켜짐 |
| `20022/tcp ALLOW, 15034/tcp ALLOW` | 두 포트만 허용 |
| `(v6)` | 같은 규칙을 IPv6 주소에도 적용 |

### 3.3 계정과 그룹

모두가 같은 권한을 갖지 않도록 역할별로 계정을 나누고, 권한은 그룹 단위로 줬습니다.

| 계정 | 역할 | agent-common | agent-core |
|---|---|:-:|:-:|
| agent-admin | 운영, 앱과 cron 실행 | O | O |
| agent-dev | 개발, `monitor.sh` 소유 | O | O |
| agent-test | 테스트 | O | X |

![계정과 그룹 확인](evidence/03-accounts.png)

| 명령어 | 설명 |
|---|---|
| `id 계정명` | 계정의 번호와 소속 그룹 보기 |

| 출력 | 해석 |
|---|---|
| `uid=1000(agent-admin)` | 계정 번호와 이름 |
| `groups=...` | 소속 그룹. agent-test에만 agent-core가 없음 |

### 3.4 디렉토리와 권한

| 경로 | 접근 가능한 그룹 | 용도 |
|---|---|---|
| `agent-app/upload_files` | agent-common | 모두가 쓰는 공유 폴더 |
| `agent-app/api_keys` | agent-core만 | 키 보관 |
| `/var/log/agent-app` | agent-core만 | 로그 보관 |

- 폴더 권한 `2770`은 소유자와 그룹만 읽고 쓸 수 있고, 새 파일이 폴더의 그룹을 물려받는다는 뜻입니다.
- ACL 기본값을 설정해, 누가 만든 파일이든 같은 그룹이 읽고 쓸 수 있게 했습니다.

agent-test로 접속해 보면 `upload_files`에는 파일을 만들 수 있지만 `api_keys`는 거부됩니다.

![권한 확인](evidence/04-permissions.png)

| 명령어 | 설명 |
|---|---|
| `ls -l` | 파일과 폴더의 권한, 소유자, 그룹 보기 |
| `getfacl api_keys` | 폴더의 상세 권한(ACL) 보기 |
| `su - agent-test` | agent-test 계정으로 전환 |
| `touch upload_files/a` | 빈 파일 만들기 (쓰기 가능한지 시험) |
| `ls api_keys` | 폴더 열어 보기 (거부되는지 시험) |

| 출력 | 해석 |
|---|---|
| `drwxrws---` | 소유자와 그룹만 읽기/쓰기 가능, 나머지는 접근 불가 |
| `+` | ACL이 추가로 설정됨 |
| `Permission denied` | agent-test는 api_keys에 접근 불가 |

### 3.5 앱 실행

agent 앱은 관제 연습용으로 제공된 프로그램입니다. 시작할 때 서버 구성을 5단계로 검사하고, 통과하면 15034번 포트를 연 뒤 CPU와 메모리 사용량을 올렸다 내리기를 반복합니다.

실행에 필요한 경로와 포트는 환경 변수로 지정했습니다.

```bash
AGENT_HOME=/home/agent-admin/agent-app
AGENT_PORT=15034
AGENT_UPLOAD_DIR=/home/agent-admin/agent-app/upload_files
AGENT_KEY_PATH=/home/agent-admin/agent-app/api_keys
AGENT_LOG_DIR=/var/log/agent-app
```

root가 아닌 agent-admin으로 실행했고, 5단계 모두 `[OK]`와 `Agent READY`가 나왔습니다.

![앱 부팅 확인](evidence/05-app-boot.png)

| 명령어 | 설명 |
|---|---|
| `cd agent-app` | 앱 폴더로 이동 |
| `./agent-app-linux-arm64` | 현재 폴더의 앱 실행 |

| 출력 | 해석 |
|---|---|
| `[1/5] ~ [5/5] [OK]` | 계정, 환경 변수, 키 파일, 포트, 로그 권한 검사 통과 |
| `Agent READY` | 앱이 정상적으로 시작됨 |
| `[Memory], [CPU]` | 앱이 자원 사용량을 바꾸는 중 |

### 3.6 monitor.sh

[monitor.sh](monitor.sh)는 아래 순서로 동작합니다.

| 순서 | 하는 일 | 문제가 있으면 |
|:-:|---|---|
| 1 | 앱 프로세스가 있는지 확인 | `exit 1`로 종료 |
| 2 | 15034번 포트가 열려 있는지 확인 | `exit 1`로 종료 |
| 3 | 방화벽이 켜져 있는지 확인 | 경고만 출력 |
| 4 | CPU, 메모리, 디스크 사용률 계산 | |
| 5 | 임계값 비교 (CPU 20%, 메모리 10%, 디스크 80% 초과) | 경고만 출력 |
| 6 | `monitor.log`에 한 줄 기록 | |

앱이 죽었거나 포트가 닫혔으면 서비스가 멈춘 것이므로 실패로 끝냅니다. 방화벽이나 자원 문제는 서비스가 아직 동작하므로 경고만 남기고 계속합니다.

**정상 실행, 그리고 닫힌 포트를 지정했을 때의 실패(`1`)**

![monitor.sh 실행](evidence/06-monitor-run.png)

| 명령어 | 설명 |
|---|---|
| `bin/monitor.sh` | 점검 스크립트 실행 |
| `AGENT_PORT=9999 bin/monitor.sh` | 이번 실행만 포트를 9999로 바꿔 실패 상황 만들기 |
| `echo $?` | 직전 명령의 종료 코드 보기 (0 정상, 1 실패) |

| 출력 | 해석 |
|---|---|
| `[OK] (PID: 5087)` | 앱이 실행 중이고 프로세스 번호는 5087 |
| `CPU / MEM / DISK` | 현재 서버의 자원 사용률 |
| `Log appended` | 로그에 한 줄 기록함 |
| `[FAIL], 1` | 9999번 포트가 닫혀 있어 실패로 종료 |

**앱이 꺼져 있을 때의 실패**

![프로세스 없음](evidence/06-monitor-process-fail.png)

| 명령어 | 설명 |
|---|---|
| `su - agent-admin` | agent-admin 계정으로 전환 |
| `agent-app/bin/monitor.sh` | 앱이 꺼진 상태에서 점검 스크립트 실행 |

| 출력 | 해석 |
|---|---|
| `[FAIL]` | 앱이 실행 중이 아님 |
| `process ... is not running` | 실패 원인. 이후 점검은 하지 않고 종료 |

**방화벽을 잠시 껐을 때의 경고**: 경고 후에도 로그 기록까지 진행합니다. 확인 후 다시 켰습니다.

![방화벽 경고](evidence/06-monitor-warnings.png)

| 명령어 | 설명 |
|---|---|
| `ufw disable` | 방화벽 끄기 (경고 시험용) |
| `agent-app/bin/monitor.sh` | 방화벽이 꺼진 상태에서 점검 스크립트 실행 |

| 출력 | 해석 |
|---|---|
| `[INACTIVE]` | 방화벽이 꺼져 있음 |
| `[WARNING]` | 경고만 하고 계속 진행 |
| `Log appended` | 경고가 있어도 로그는 기록됨 |

### 3.7 로그 누적과 cron 자동 실행

agent-admin의 crontab에 매분 실행을 등록했습니다. `* * * * *`는 분, 시, 일, 월, 요일이 모두 "매번"이라는 뜻입니다.

```
* * * * * /home/agent-admin/agent-app/bin/monitor.sh >> /var/log/agent-app/monitor.cron.out 2>&1
```

로그는 정해진 형식으로 한 줄씩 쌓입니다.

```
[2026-12-28 14:01:02] PID:5087 CPU:2.4% MEM:8.3% DISK_USED:2%
```

아래 화면에서 매분 02~03초에 새 줄이 생기는 것이 cron의 자동 실행입니다. 13:55:50과 14:00:51은 직접 실행한 기록이고, 중간에 PID가 바뀐 것은 앱을 다시 실행했기 때문입니다.

![cron과 로그 확인](evidence/07-08-cron-log.png)

| 명령어 | 설명 |
|---|---|
| `crontab -l` | 등록된 자동 실행 목록 보기 |
| `cd /var/log/agent-app` | 로그 폴더로 이동 |
| `tail monitor.log` | 로그의 마지막 10줄 보기 |

| 출력 | 해석 |
|---|---|
| `* * * * *` | 매분 실행 |
| `[날짜 시각]` | 점검한 시각. 1분 간격으로 늘어남 |
| `PID` | 앱의 프로세스 번호 |
| `CPU / MEM / DISK_USED` | 그 시각의 서버 자원 사용률 |

**로그 용량 관리**: 로그가 계속 쌓이면 디스크가 가득 찰 수 있습니다. 그래서 `monitor.sh`는 기록하기 직전에 크기를 확인합니다. 10MB 이상이면 가장 오래된 `monitor.log.9`를 지우고 번호를 하나씩 뒤로 민 다음 새 파일에 씁니다. 최대 10개 파일만 유지됩니다.

## 4. 막혔던 부분과 해결

| 문제 | 원인 | 해결 |
|---|---|---|
| 앱이 Boot 2단계에서 `Key Path Mismatch`로 실패 | 미션 문서는 `AGENT_KEY_PATH`를 키 파일 경로로 안내하지만 앱은 폴더 경로를 요구 | 값을 `api_keys` 폴더로 변경 |
| 앱이 3단계에서 `Missing File: secret.key`로 실패 | 미션 문서의 파일명은 `t_secret.key` | `t_secret.key`는 두고 `secret.key` 링크를 추가 |
| agent-admin으로 `ufw disable`을 하면 오류 | 방화벽 변경은 root만 가능 | root로 돌아가 실행. agent-admin에는 상태 조회만 허용 |
| `monitor.sh`가 `[FAIL]`로 끝남 | 터미널을 닫아 앱도 함께 종료됨 | 앱을 백그라운드로 실행 |

## 5. 배운 점

- **필요한 포트만 연다**: 기본을 차단으로 두면 실수로 켠 프로그램도 외부에 노출되지 않는다.
- **필요한 권한만 준다**: 공유 폴더와 보안 폴더를 나누면 계정 하나가 뚫려도 피해 범위가 줄어든다.
- **환경 변수로 설정을 분리한다**: 경로나 포트가 바뀌어도 코드를 고치지 않아도 된다. cron은 셸 설정 파일을 읽지 않으므로 crontab에도 따로 적어야 한다.
- **종료 코드가 중요하다**: `exit 1`로 끝나면 사람이 화면을 보지 않아도 다른 프로그램이 실패를 알 수 있다.
- **로그는 남기는 것만큼 정리도 중요하다**: 정리하지 않은 로그가 디스크를 채우면 그 자체가 장애가 된다.

## 6. 실행 방법

macOS와 [OrbStack](https://orbstack.dev) 기준입니다. 과제에서 제공하는 `agent-app.zip`은 저장소에 없으므로 `app/agent-app/`에 먼저 풀어야 합니다.

```bash
# 서버 생성과 구성
orb create ubuntu:jammy codyssey-monitor
orb -m codyssey-monitor -u root bash "$PWD/setup/setup.sh"

# 앱 실행 (이 터미널은 열어 둔다)
orb -m codyssey-monitor -u root su - agent-admin
agent-app/agent-app-linux-arm64      # Intel Mac은 agent-app-linux-x86

# 새 터미널에서 동작 검증
orb -m codyssey-monitor -u root bash "$PWD/tests/verify.sh"
```

> `setup.sh`는 SSH 포트, 방화벽, 계정을 바꾸므로 실습용 서버에서만 실행하세요.

| 파일 | 역할 |
|---|---|
| [monitor.sh](monitor.sh) | 상태 점검과 로그 기록 |
| [setup/setup.sh](setup/setup.sh) | 서버 구성 자동화 |
| [tests/verify.sh](tests/verify.sh) | 권한, 관제, 로그 관리 검증 |
