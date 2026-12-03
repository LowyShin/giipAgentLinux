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
