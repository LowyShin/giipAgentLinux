# CQE

CQE (Queue & Event) 관련 스크립트 및 문서

## 📄 파일 목록

### 실행 스크립트
- `giipCQE.sh` - CQE 메인 스크립트
- `giipCQECtrl.sh` - CQE 제어 스크립트
- `host-probe.cqe.sh` - 호스트 자유 질의 프로브 (GIIP 6233, Linux leg). 질문을 받아 결정적 사실을 수집하고 gair 경유로 조사한 뒤 결과를 tKVS에 저장한다 (`kType="<hostname>.probe"`). 사용법: `bash cqe/host-probe.cqe.sh <ProbeId> <Question>` — 테스트는 `bash tests/test-host-probe.sh` (오프라인, stub 사용)
  - gair 인증은 **SK 단독**이다(2026-11-24 결정, GIIP 6233). 토큰은 호스트 에이전트 설정(`giipAgent.cnf` 의 `sk=` 또는 CQE 가 주입하는 `sk` 환경변수)이고, CSN 은 서버가 SK 에서 정한다. 함수 키(`x-functions-key`)를 찾는 단계는 없다 — 설정에 `gairfunctionkey` / `agentfunctionkey` 가 있어도 쓰지 않는다.
  - gair 엔드포인트: `POST <gair base>/v1/messages` — 헤더 `Authorization: Bearer <SK>`, `x-giip-project: <프로젝트 식별자>`, `anthropic-version: 2023-06-01`.
  - 조사 경로: `claude` CLI 가 있으면 `claude -p` 로, 없으면 위 엔드포인트를 직접 호출한다. 두 경로 모두 같은 SK 토큰을 쓴다.

### 문서
- `CQE_TEST_GUIDE.md` - CQE 테스트 가이드

### 라이브러리 (lib/)
- `../lib/cqe.sh` - 큐 조회 래퍼(`queue_get`). 공개 진입점은 `queue_get` 이고, 실제 API 호출은 `_queue_get_impl` 이 담당한다. `queue_get` 는 폴링 결과 판정과 하트비트 기록까지 맡는다.
- `../lib/cqe_heartbeat.sh` - CQE 폴링 하트비트 기록기 (giip #7235, 단위 2)

## 📈 폴링 하트비트 (giip #7235, 단위 2)

### 무엇을 위한 것인가

큐를 폴링했는데 실행할 일이 없으면, DB 밖에서는 **"에이전트가 죽었다"와 "일 없음"을 구분할
수단이 없었다.** 실행 행이 없으면 흔적이 남지 않기 때문이다(2026-12-04, giip #6836 원인 조사
계기 — 실행 전 스냅샷을 정지로 오독한 사례).

그래서 **큐를 폴링할 때마다 — 실행이 없어도 — tKVS 에 폴링 흔적을 남긴다.**

| 최근 하트비트 행 | 해석 |
|---|---|
| 행이 없음 | 폴링이 돌지 않고 있다 — 에이전트 사망·정지·크론 중단 |
| `result` = `no_work` | 살아 있다. 실행할 일이 없다 |
| `result` = `error` | 살아 있다. 하지만 폴링이 실패하고 있다 |
| `result` = `work` | 살아 있다. 실행 대상을 받아 실행했다 |

### KVS 행 형태

기존 쓰기 경로(`lib/kvs.sh` `kvs_put` → API `KVSPut kType kKey kFactor kValue` →
`pApiKVSPutbySk`)를 그대로 쓴다.

```
kType   = 'lssn'
kKey    = <lssn>
kFactor = 'cqe_poll_heartbeat'
```

값 형식 (JSON):

```json
{"event":"poll","ts":"2026-12-04T04:12:33Z","lssn":71221,"hostname":"cctrank03",
 "result":"no_work","pollSeq":128,"noExecCount":97,"idleSeq":12,
 "durationMs":412,"caller":"agent","version":"3.00"}
```

| 필드 | 뜻 |
|---|---|
| `event` | `"poll"` 고정 |
| `ts` | 폴링 시각 (UTC ISO-8601) |
| `lssn` / `hostname` | 서버 번호 / 호스트명 |
| `result` | `work`(실행 대상을 받음) · `no_work`(폴링했으나 일 없음) · `error`(폴링 실패) |
| `pollSeq` | 이 호스트의 누적 폴링 횟수 — **에이전트가 재시작되면 1 로 되돌아간다** |
| `noExecCount` | 누적 "일 없음" 폴링 횟수 — 폴링 실패(error)는 세지 않는다 |
| `idleSeq` | 연속 "일 없음" 폴링 횟수 — `work` 나 `error` 가 끼면 0 으로 초기화된다 |
| `durationMs` | 폴링 소요 시간 |
| `caller` | 폴링 경로 — `agent`(에이전트 본체) 기본, 진단 도구는 `gateway_probe` |
| `version` | 에이전트 버전 |

**넣지 않는 것**: `sk`·`ak` 등 비밀값, 큐 본문(`ms_body`), 스크립트 내용.

### 왜 `cqe_exec_log` (#6993) 와 별도 factor 인가

`cqe_exec_log` 는 **"실행이 일어났을 때"만** 쌓인다. 폴링 하트비트는 1분 주기로 계속 쌓이므로
같은 factor 에 섞으면 KVS 조회(recent 30행) 창에서 실행 이벤트가 밀려나 보이지 않게 된다.
분리하면 각 조회 창이 자기 목적의 행만 보여준다. 조회 경로는 둘 다 기존 KVS API(`KVSList`)
그대로다 — `KVSList kType=lssn kKey=<lssn> kFactor=cqe_poll_heartbeat`.

### 폴링 경로와 기록 시점

- 하트비트 행은 **폴링이 끝난 뒤**에 쓴다. 그래서 "최근 행이 있다"는 "폴링이 끝까지 돌았다"는
  뜻이다.
- 기존 코드(`lib/cqe.sh`)가 폴링 **전에** 남기는 `cqe_api_call_debug` 행은 반대다 — 그 행이
  있으면 "폴링을 시작했으나 끝내지 못했다"는 뜻이다. 두 기록은 서로 다른 질의에 답한다.
- `cqe/giipCQE.sh` 데몬은 자체 `fetch_queue` 를 쓰고 `lib/` 를 읽지 않아, 이번 변경의
  하트비트 대상이 아니다(별도 단위).

### 쓰기 실패 격리

하트비트 쓰기가 폴링을 막지 않는다. 실패하면 로컬 로그에만 남긴다
(`giipAgentWin` #6993 의 `CqeExecLog` 와 동일한 원칙).

### 상태 파일 (카운터)

`pollSeq`·`noExecCount`·`idleSeq` 는 에이전트 로그 디렉터리(`LOG_DIR`, 없으면 `log/`,
그것도 없으면 `/tmp`)에 `cqe_poll_heartbeat_<lssn>_<caller>.state` 로 둔다. 폴링 경로별로
파일명을 나눈 이유는 — 진단 프로브가 원격 서버 lssn 을 함께 세면 안 되므로 —
이다. 파일이 없거나 값이 깨져 있으면 카운터는 1 부터 다시 시작한다(재시작과 같은 의미).

### 검증

```bash
# 하트비트 검증 (오프라인, stub 사용)
bash tests/test-cqe-poll-heartbeat.sh

# 회귀 — 큐 응답 처리·재시도
bash tests/test-cqe-queue-retry.sh
```

## 🚀 사용법

```bash
# CQE 실행
bash giipCQE.sh

# CQE 제어 (시작/중지/상태 확인)
bash giipCQECtrl.sh [start|stop|status]
```

## 📖 참고

더 자세한 테스트 방법은 `CQE_TEST_GUIDE.md`를 참고하세요.

테스트 스크립트는 `../tests/test-cqe-queue.sh`에서 찾을 수 있습니다.
