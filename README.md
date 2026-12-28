# linux-server-monitor

Ubuntu 22.04 서버에 보안·권한 설정을 하고, 앱의 상태와 시스템 자원을 매분 기록하는 Bash 관제 스크립트입니다.

**제출 문서: [요구사항 수행 내역서](docs/요구사항-수행-내역서.md)** (설정 기록, 필수 증거 8종, 로그 용량관리 증거)

## 구성 내용

- **SSH**: 포트 20022, root 원격 로그인 차단
- **방화벽(UFW)**: 인바운드 20022/tcp, 15034/tcp만 허용
- **계정/권한**: 역할별 계정 3개와 그룹 2개, ACL로 공유 디렉토리와 보안 디렉토리 분리
- **관제**: `agent-admin`의 cron이 `monitor.sh`를 매분 실행

## 스크립트

| 파일 | 역할 |
|---|---|
| [monitor.sh](monitor.sh) | 프로세스·포트 확인, 방화벽 점검, CPU/MEM/DISK 수집과 경고, 로그 기록 및 회전(10MB, 10개) |
| [report.sh](report.sh) | `monitor.log`의 평균/최대/최소 요약, 구간 지정 가능 (보너스 1) |
| [retention.sh](retention.sh) | 7일 지난 로그 압축·보관, 30일 지난 압축본 삭제 (보너스 2) |
| [setup/setup.sh](setup/setup.sh) | 서버 구성 전체를 적용 |
| [tests/verify.sh](tests/verify.sh) | 권한, 관제, 로그 회전, 보존 정책 검증 (38개 항목) |
| [evidence/capture.sh](evidence/capture.sh) | 로그 회전 증거의 출력 수집과 PNG 생성 |

로그 형식:

```
[2026-12-28 00:58:02] PID:11026 CPU:2.9% MEM:8.6% DISK_USED:2%
```

`monitor.sh` 종료 코드는 정상(경고 포함) `0`, 프로세스·포트 이상 `1`, 로그 기록 등 내부 오류 `2`입니다.

## 실행 방법

macOS와 [OrbStack](https://orbstack.dev) 기준입니다. `evidence/capture.sh`에는 Google Chrome도 필요합니다.

1. 과제에서 제공하는 `agent-app.zip`을 `app/agent-app/`에 풉니다. 저장소에는 포함하지 않았습니다.
2. 저장소 루트에서 실행합니다.

```bash
orb create ubuntu:jammy codyssey-monitor
orb -m codyssey-monitor -u root bash "$PWD/setup/setup.sh"
orb -m codyssey-monitor -u root su - agent-admin               # 접속 후 agent-app/agent-app-linux-arm64 실행
orb -m codyssey-monitor -u root bash "$PWD/tests/verify.sh"    # 새 터미널에서, 앱이 떠 있는 상태로
```

> `setup.sh`는 SSH 포트, 방화벽, 계정을 바꾸므로 실습용 서버에서만 실행하세요.

## 문서

- [요구사항 수행 내역서](docs/요구사항-수행-내역서.md)
- [작업 과정 요약](docs/작업-과정.md)
- [구현 계획](plan.md)
- [증거 자료](evidence/)
