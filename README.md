# GIIP Agent for Linux

![GIIP Logo](https://giipasp.azurewebsites.net/logo.png)

**Version**: 3.0 (Modular Architecture)

> [!WARNING]
> **Use `giipAgent3.sh` instead of `giipAgent.sh`!**
> `giipAgent.sh` is a legacy single-file version (v1.x) and is **deprecated**. 
> All new features (Gateway Mode, Auto-Discovery, Process List, etc.) are implemented in `giipAgent3.sh` and its `lib/` modules.

## 🌟 개념

GIIP Agent는 서버 모니터링 및 원격 관리 시스템입니다.

**주요 기능:**
- ✅ CQE (Command Queue Execution) - 중앙에서 원격 명령 실행
- ✅ Gateway Mode - 다중 서버 관리 (SSH 기반)
- ✅ Auto-Discovery - 인프라 자동 수집 (OS, 하드웨어, 소프트웨어, 서비스)
- ✅ KVS 로깅 - 모든 실행 이력 자동 기록
- ✅ CQE 폴링 하트비트 - 큐 폴링 흔적을 tKVS 에 기록 (에이전트 정지 vs 일 없음 구분, giip 7235)
- ✅ 5분 주기 하트비트 리포팅

**배포 옵션:**
- **표준 에이전트**: 각 서버에 직접 설치
- **Gateway 에이전트**: 게이트웨이 서버에 설치하여 다중 서버 관리

## 📁 디렉토리 구조

```
giipAgentLinux/
├── 📄 giipAgent3.sh          # 메인 에이전트 (권장)
├── 📄 giipAgent.cnf          # 설정 파일 (템플릿)
├── 📄 README.md              # 이 문서
│
├── 📁 docs/                  # 상세 문서 모음
├── 📁 lib/                   # 핵심 라이브러리 함수
├── 📁 scripts/               # 기본 스크립트 및 운영 관리 스크립트
├── 📁 scripts/               # 유틸리티 스크립트 (진단, 모니터링)
├── 📁 gateway/               # Gateway 모드 관련
├── 📁 cqe/                   # CQE (Command Queue Execution)
├── 📁 admin/                 # 관리자 스크립트 (설치, 등록)
└── 📁 tests/                 # 테스트 스크립트
```

## 🚀 빠른 시작

### 1. 설치

```bash
# 어디든 설치 가능 (예시: /home/shinh/scripts/infraops01/giipAgentLinux)
git clone https://github.com/LowyShin/giipAgentLinux.git /path/to/giipAgentLinux
cd /path/to/giipAgentLinux

# 설정 파일 준비 (레포지토리 부모 디렉토리에 위치해야 함!)
cd ..
cp giipAgentLinux/giipAgent.cnf ./
vi giipAgent.cnf  # sk, lssn 입력
cd giipAgentLinux

# 설치 (현재 디렉토리 기반으로 자동 감지)
sudo ./admin/giipcronreg.sh
```

**⚠️ 중요:** `giipAgent.cnf`는 **giipAgentLinux 레포지토리의 부모 디렉토리**에 위치해야 합니다!

#### lssn 자동 등록 (`lssn="0"`)

`lssn` 을 모르면 `lssn="0"` 그대로 두고 실행하면 됩니다(`lssn=0`, `lssn='0'` 도 동일).

- `giipAgent3.sh` 첫 실행 시 서버를 자동 등록하고, 발급된 lssn 을 `giipAgent.cnf` 의
  `lssn=` 줄에 기록합니다. 다음 실행부터는 그 lssn 을 사용하므로 재등록되지 않습니다.
- 기록은 파일을 교체(rename)하지 않고 **내용만 덮어써** inode 를 유지합니다. 따라서 Docker 에서
  `-v /host/giipAgent.cnf:/path/giipAgent.cnf` 처럼 **cnf 를 단일 파일로 bind mount 해도 동작**합니다.
- cnf 가 **읽기전용**(`:ro` mount 등)이면 같은 디렉토리의 **`giipAgent.lssn`** 사이드카 파일에 lssn 을
  기록하고, 이후 실행은 cnf 의 lssn 이 0 이면 사이드카 값을 사용합니다. 이때 로그에 ERROR 로
  "cnf 에 `lssn="<번호>"` 를 넣어 달라"는 안내가 남습니다 — 가능하면 cnf 에 옮겨 적으세요.
  (cnf 에 0 이 아닌 lssn 이 있으면 항상 cnf 가 우선합니다.)
- 등록에 실패하면(API 오류, 응답에 lssn 없음) 응답 앞부분을 로그에 남기고 **수집 모드를 실행하지 않고
  종료(exit 1)** 합니다. 다음 cron 주기에 다시 등록을 시도합니다.
- 컨테이너를 새로 만들 때마다 lssn 을 유지하려면 cnf(또는 cnf 가 있는 디렉토리)를 볼륨으로 유지하세요.

**설정 파일 위치 구조:**
```
/path/to/installation/              ← 설치 위치 (어디든 가능)
├── giipAgent.cnf                   ✅ 설정 파일 (여기!)
└── giipAgentLinux/                 ← 레포지토리 루트
    ├── giipAgent3.sh
    ├── cqe/
    │   └── giipCQE.sh              (../giipAgent.cnf를 찾음)
    └── scripts/
```

- 설치 경로: `/path/to/giipAgentLinux/` (어디든 가능)
- 설정 파일: `/path/to/giipAgent.cnf` (부모 디렉토리) ✅
- 로그: 스크립트별로 `/tmp/` 또는 `/var/log/` 사용

### 2. 설정 확인

```bash
# 설정 파일 확인 (레포지토리 부모 디렉토리에서)
cd /path/to/installation
cat giipAgent.cnf | grep -E "sk=|lssn=|apiaddrv2="

# Cron 등록 확인
# ⚠️ 설치는 `sudo ./admin/giipcronreg.sh`로 실행하므로 크론은 root 계정에 등록됩니다.
#    일반 사용자 `crontab -l`은 "no crontab for <user>"가 뜰 수 있으니 sudo로 확인하세요.
sudo crontab -l | grep giip
```

### 3. 배포 모드 선택

**표준 모드** (각 서버에 직접 설치)
```bash
# 설치 디렉토리에서 실행 (위치 무관)
bash giipAgent3.sh

# CQE 테스트 (어디든 설치 가능)
bash cqe/giipCQE.sh --test
```

**Gateway 모드** (다중 서버 관리)
- 설정: [Gateway 빠른 시작](gateway/GATEWAY_QUICKSTART_KR.md)

## 📚 문서 링크

### 📊 서비스 모니터 아키텍처 (Service Monitor Flow)
Service Monitor는 에이전트 스크립트, API, 데이터베이스 간의 유기적 흐름을 시각화합니다. 사용자는 노드 위치를 드래그하여 조정할 수 있으며, **SAVE LAYOUT** 기능을 통해 브라우저에 배치를 영구히 보존할 수 있습니다.

```mermaid
graph LR
    subgraph Client
        Web[Web Dashboard]
    end

    subgraph Input_Storage
        URLT[tURLTestRequest]
        ERR[ErrorLogs]
    end

    subgraph Scripts
        HC[exec-health-check.sh]
        MQEA[execmqeadv.sh]
        MQE[execmqe.sh]
        AICQE[exec-aicqe-service.sh]
        URL[exec-url-tester.sh]
    end

    subgraph Output_Storage
        MQL[tMQLog]
        SKL[tSkillExecution]
    end

    Web -- Request --> URLT
    URLT -- Poll --> URL
    URL -- Complete --> URLT
    
    ERR -- Scout --> AICQE
    AICQE -- Execute --> SKL
    
    HC -- Report --> MQL
    MQL -- Analyze --> MQEA
    MQL -- Send --> MQE
```

### 🆕 핵심 문서
- **[유지보수 주의사항](MAINTENANCE_PRECAUTIONS.md)** - ⭐ 개발 및 유지보수 시 필수 준수 사항
- **[설정 파일 위치 가이드](../giipdb/docs/GIIP_CONFIG_FILE_LOCATION.md)** - ⭐ giipAgent.cnf 위치 명확화
- **[CQE 명세서](docs/CQE_SPECIFICATION.md)** - 원격 명령 실행 시스템
- **[giipAgent3.sh 명세서](docs/GIIPAGENT3_SPECIFICATION.md)** - 실행 조건, 동작 흐름

### 📋 개념 & 아키텍처
- [모듈식 아키텍처](docs/MODULAR_ARCHITECTURE.md) - v3.0 설계
- [giipAgent3.sh 명세서](docs/GIIPAGENT3_SPECIFICATION.md) - 실행 조건, 동작 흐름
- [SSH 연결 모듈](docs/SSH_CONNECTION_MODULE_GUIDE.md) - SSH 테스트 모듈
- [Auto-Discovery 아키텍처](docs/AUTO_DISCOVERY_ARCHITECTURE.md) - 자동 수집 구조
- [서비스 필터링](docs/SERVICE_PACKAGE_FILTER.md) - 소프트웨어 필터 규칙

### 🚀 기능별 가이드
- **[CQE 명세서](docs/CQE_SPECIFICATION.md)** - 원격 명령 실행 시스템
- **[DPA 통합 가이드](docs/DPA_INTEGRATION_TEST.md)** - 데이터베이스 성능 분석
- **[Utility Scripts 가이드](docs/UTILITY_SCRIPTS_GUIDE.md)** - 진단 및 모니터링 스크립트

### 🏢 Gateway 모드
- **[Gateway 설정 철학](docs/GATEWAY_CONFIG_PHILOSOPHY.md)** - 필독!
- **[Gateway 설정 가이드](docs/GATEWAY_SETUP_GUIDE.md)** - 실제 환경 설정
- [Gateway 빠른 시작](gateway/GATEWAY_QUICKSTART_KR.md) - 한글 가이드
- [Gateway README](gateway/README_GATEWAY.md) - 전체 매뉴얼

### 🔧 운영 & 문제해결
- **[문제 해결 가이드](docs/TROUBLESHOOTING_GUIDE.md)** - 일반 문제 해결
- **[제거 가이드](docs/UNINSTALLATION.md)** - 설치 제거

### 🔗 외부 문서
- [GIIP Dev Agent (Multi-Agent Framework)](https://github.com/LowyShin/giip-dev-agent) - 🤖 자율 멀티 에이전트 프레임워크 (신규!)
- [API 엔드포인트 비교](../giipfaw/docs/API_ENDPOINTS_COMPARISON.md) - giipApi vs giipApiSk vs giipApiSk2
- [Agent 설치 가이드](../giipdb/docs/AGENT_INSTALLATION_GUIDE.md) - 전체 설치 프로세스
- [테스트 서버 설정](../giipdb/docs/TEST_SERVER_INSTALLATION.md) - 테스트 환경
- [보안 체크리스트](../giipdb/docs/SECURITY_CHECKLIST.md) - 보안 점검

## ⚠️ 주의사항

### 설정 파일 위치 (절대 중요!)
- **템플릿**: `giipAgentLinux/giipAgent.cnf` (저장소 내 - 참고용)
- **실제 사용**: 레포지토리 **부모 디렉토리**의 `giipAgent.cnf`
  - 예: `/home/username/scripts/infraops01/giipAgent.cnf`
  - 상대 경로: `${SCRIPT_DIR}/../giipAgent.cnf`

### 프로덕션 문제 해결
```bash
# ❌ 잘못된 위치들 (파일이 없음)
cat ~/giipAgent/giipAgent.cnf                    # 이곳에는 없음!
cat /home/username/giipAgent/giipAgent.cnf      # 이곳에도 없음!

# ✅ 올바른 위치
cd /path/to/installation
cat giipAgent.cnf

# 원격 서버에서 확인
ssh user@server "cd /path/to/installation; cat giipAgent.cnf"
```

### 설정 파일이 없으면
```bash
# 스크립트 실행 시 에러
# ❌ ERROR: Config file not found: ...

# 해결: 부모 디렉토리에 생성
cd /path/to/installation
cat > giipAgent.cnf << 'EOF'
sk="your-secret-key-here"
lssn="0"
giipagentdelay="60"
apiaddrv2="https://giipfaw.azurewebsites.net/api/giipApiSk2"
EOF
chmod 644 giipAgent.cnf
```

자세한 설정 정보는 **[GIIP_CONFIG_FILE_LOCATION.md](../giipdb/docs/GIIP_CONFIG_FILE_LOCATION.md)** 참조

## 🔗 GIIP·GAIA 관련 문서

- **GAIA 소개와 시작 안내**: https://giip.littleworld.net/ko/gaia — 가입부터 첫 호출까지의 동선
- **GAIA 에이전트 연결 문서**: https://giip.littleworld.net/gaia-setup.md — AI 에이전트가 읽고 연결하는 설정 문서
- **GAIA 에이전트 사실 문서**: https://giip.littleworld.net/gair-agent.md
- **신규 프로젝트 디플로이 가이드**: https://giip.littleworld.net/ko/guides/new-project-deploy

## 📞 지원

- **GitHub Issues**: https://github.com/LowyShin/giipAgentLinux/issues
- **Email**: support@giip.io
- **Web**: https://giipasp.azurewebsites.net

## 📄 라이선스

인프라 관리 및 모니터링용 무료 사용
