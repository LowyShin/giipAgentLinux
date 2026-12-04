#!/bin/bash
# giip #7235 (단위 2 — Linux 폴링 하트비트) 검증 스크립트
#
# 실제 product 코드(lib/cqe.sh → lib/cqe_heartbeat.sh)를 그대로 source 하고
# curl / sleep / log_error / log_message / kvs_put 을 모의(mock)해 각 폴링 분기를 구동한다.
# 네트워크는 전혀 호출하지 않는다(kvs_put 을 캡처해서 대신 쓴다).
#
# 검증 항목:
#   (H1) 폴링할 때마다 하트비트 행이 1건 기록된다 — 실행이 없어도(일 없음) 기록된다
#   (H2) 결과 분류 — work / no_work / error 가 올바르게 기록된다
#   (H3) 카운터 — pollSeq 는 누적, noExecCount 는 "일 없음" 만 증가,
#        idleSeq 는 연속 "일 없음" 이며 work·error 에서 0 으로 초기화된다
#   (H4) 하트비트 쓰기 실패가 폴링 결과(rc)와 큐 처리�� 막지 않는다
#   (H5) 기록 값에 lssn·호스트명·폴링 시각·미실행 건수가 있고 비밀값이 없다
#   (H6) lssn=0·인자 누락 등 행�� 만들 수 없는 경로에서는 기록하지 않는다
#   (H7) 이전 폴링이 남긴 출력 파일 때문에 work 로 오판되지 않는다
#   (H8) 상태 파일이 깨져도 에이전트는 계속 동작하고 카운터가 1 로 시작한다
#   (H9) 폴링 경로(caller)가 기록에 남고 상태 파일이 경로별로 분리된다

set -u
SCRIPT_DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" && pwd )"
CQE_LIB="${SCRIPT_DIR}/../lib/cqe.sh"

if [ ! -f "$CQE_LIB" ]; then
	echo "❌ Error: cqe.sh not found — expected: $CQE_LIB"
	exit 1
fi

# --- 모의 시나리오 변수 ---
FAIL_TIMES=0          # 앞에서부터 연속 실패할 시도 횟수
FAIL_EXIT=0           # 실패 구간 curl 종료코드
FAIL_HTTP="000"       # 실패 구간 HTTP 상태 코드
FAIL_WRITE=""         # 실패 구간 응답 본문
OK_HTTP="200"         # 성공 구간 HTTP 상태 코드
OK_WRITE=""           # 성공 구간 응답 본문

# --- 모의 실행 기록 ---
CURL_CALLS=0
SLEEP_CALLS=""
CAPTURED_ERR=""
KVS_CALLS=0           # kvs_put 호출 횟수 (기존 cqe_api_call_debug 기록 포함)
KVS_HB_CALLS=0        # 그중 하트비트(cqe_poll_heartbeat) 기록 횟수
KVS_FACTOR=""         # 마지막 kvs_put 의 kFactor
KVS_KEY=""            # 마지막 kvs_put 의 kKey
KVS_VALUE=""          # 마지막 kvs_put 의 kValue
KVS_PUT_FAIL=0        # 1 이면 kvs_put 이 실패(비 0) 를 반환한다

# --- 모의 함수 ---
curl() {
	local out="" prev=""
	for a in "$@"; do
		[ "$prev" = "-o" ] && out="$a"
		prev="$a"
	done
	CURL_CALLS=$((CURL_CALLS + 1))
	local body="" code="" rc=0
	if [ "$CURL_CALLS" -le "$FAIL_TIMES" ]; then
		body="$FAIL_WRITE"; code="$FAIL_HTTP"; rc="$FAIL_EXIT"
	else
		body="$OK_WRITE"; code="$OK_HTTP"; rc=0
	fi
	if [ -n "$out" ]; then
		printf '%s' "$body" > "$out"
	fi
	printf '%s' "$code"
	return "$rc"
}
sleep() { SLEEP_CALLS="${SLEEP_CALLS}${1} "; }
log_error()   { CAPTURED_ERR="${CAPTURED_ERR}${2}|${1}"$'\n'; }
log_message() { :; }
kvs_put() {
	KVS_CALLS=$((KVS_CALLS + 1))
	KVS_FACTOR="$3"
	KVS_KEY="$2"
	KVS_VALUE="$4"
	# 기존 코드(lib/cqe.sh)가 매 폴링마다 남기는 cqe_api_call_debug 기록과 구분한다
	[ "$3" = "cqe_poll_heartbeat" ] && KVS_HB_CALLS=$((KVS_HB_CALLS + 1))
	[ "$KVS_PUT_FAIL" = "1" ] && return 1
	return 0
}
export -f curl sleep log_error log_message kvs_put 2>/dev/null || true

# 전역 요구 변수 (product 코드가 요구하는 이름)
sk="dummy-sk-value-should-never-be-recorded"
apiaddrv2="http://dummy.local/api"

# 하트비트 상태 파일을 테스트 전용 디렉터리에 격리한다.
TEST_TMP="$(mktemp -d)"
export LOG_DIR="${TEST_TMP}/log"
mkdir -p "$LOG_DIR"
trap 'rm -rf "$TEST_TMP"' EXIT

# shellcheck disable=SC1090
source "$CQE_LIB"

PASS=0; FAIL=0
# check <이름> <조건결과(0=성공)> <기대값> <실제값>
check() {
	local name="$1" ok="$2" exp="$3" act="$4"
	if [ "$ok" = "0" ]; then
		PASS=$((PASS+1)); printf 'PASS  %-46s %s=%s\n' "$name" "${5:-value}" "$act"
	else
		FAIL=$((FAIL+1)); printf 'FAIL  %-46s %s: got=%s expected=%s\n' "$name" "${5:-value}" "$act" "$exp"
	fi
}
# jq 로 기록 값에서 필드 하나를 뽑는다
kvs_field() { printf '%s' "$KVS_VALUE" | jq -r "$1" 2>/dev/null; }

SCRIPT_JSON='{"RstVal":"200","data":[{"ms_body":"echo hi","script_type":"sh"}]}'
EMPTY_MS_BODY_JSON='{"RstVal":"200","data":[{"ms_body":"","script_type":"sh"}]}'
NO_QUEUE_JSON='{"RstVal":"404","ProcName":"no queue"}'

echo "=== giip #7235 CQE 폴링 하트비트 검증 ($(date '+%Y-%m-%d %H:%M:%S')) ==="
echo "대상: $CQE_LIB"
echo "상태 파일: ${LOG_DIR}"
echo

# =============================================================================
# H1/H2 — 폴링할 때마다 1건 기록되고 결과가 올바르다
# =============================================================================
# (1) 실행 대상을 받은 경우 → work
FAIL_TIMES=0; OK_HTTP="200"; OK_WRITE="$SCRIPT_JSON"; KVS_CALLS=0; KVS_HB_CALLS=0
OUT_FILE="${TEST_TMP}/out1.sh"
queue_get "71221" "test-host" "Ubuntu 22.04" "$OUT_FILE" >/dev/null 2>&1
rc=$?
check "H1 work 폴링 → 하트비트 1건" "$([ "$KVS_HB_CALLS" = "1" ] && echo 0 || echo 1)" "1" "$KVS_HB_CALLS" "hbCalls"
check "H2 work 결과 분류" "$([ "$(kvs_field '.result')" = "work" ] && echo 0 || echo 1)" "work" "$(kvs_field '.result')" "result"
check "H2 factor 이름" "$([ "$KVS_FACTOR" = "cqe_poll_heartbeat" ] && echo 0 || echo 1)" "cqe_poll_heartbeat" "$KVS_FACTOR" "kFactor"
check "H2 kType/kKey" "$([ "$KVS_KEY" = "71221" ] && echo 0 || echo 1)" "71221" "$KVS_KEY" "kKey"
check "H2 event 값" "$([ "$(kvs_field '.event')" = "poll" ] && echo 0 || echo 1)" "poll" "$(kvs_field '.event')" "event"

# (2) 일 없음(404) → no_work — 실행이 없어도 기록되어야 한다
FAIL_TIMES=0; OK_HTTP="200"; OK_WRITE="$NO_QUEUE_JSON"; KVS_CALLS=0; KVS_HB_CALLS=0
OUT_FILE="${TEST_TMP}/out2.sh"
queue_get "71221" "test-host" "Ubuntu 22.04" "$OUT_FILE" >/dev/null 2>&1
check "H1 일 없음에도 기록" "$([ "$KVS_HB_CALLS" = "1" ] && echo 0 || echo 1)" "1" "$KVS_HB_CALLS" "hbCalls"
check "H2 no_work 결과 분류" "$([ "$(kvs_field '.result')" = "no_work" ] && echo 0 || echo 1)" "no_work" "$(kvs_field '.result')" "result"

# (3) 폴링 실패 → error
FAIL_TIMES=99; FAIL_EXIT=7; FAIL_HTTP="000"; FAIL_WRITE=""; OK_HTTP="200"; OK_WRITE="$SCRIPT_JSON"; KVS_CALLS=0
OUT_FILE="${TEST_TMP}/out3.sh"
queue_get "71221" "test-host" "Ubuntu 22.04" "$OUT_FILE" >/dev/null 2>&1
check "H2 error 결과 분류" "$([ "$(kvs_field '.result')" = "error" ] && echo 0 || echo 1)" "error" "$(kvs_field '.result')" "result"

# =============================================================================
# H3 — 카운터
# =============================================================================
# 지금까지의 폴링: work(1) → no_work(2) → error(3)
#   pollSeq=3, noExecCount=1, idleSeq=0 (error 가 끊음)
check "H3 pollSeq 누적" "$([ "$(kvs_field '.pollSeq')" = "3" ] && echo 0 || echo 1)" "3" "$(kvs_field '.pollSeq')" "pollSeq"
check "H3 noExecCount 는 일 없음 만" "$([ "$(kvs_field '.noExecCount')" = "1" ] && echo 0 || echo 1)" "1" "$(kvs_field '.noExecCount')" "noExecCount"
check "H3 error 가 idleSeq 를 끊음" "$([ "$(kvs_field '.idleSeq')" = "0" ] && echo 0 || echo 1)" "0" "$(kvs_field '.idleSeq')" "idleSeq"

# 연속 2회 일 없음 → idleSeq=2, noExecCount=3
FAIL_TIMES=0; OK_HTTP="200"; OK_WRITE="$NO_QUEUE_JSON"
OUT_FILE="${TEST_TMP}/out4.sh"
queue_get "71221" "test-host" "Ubuntu 22.04" "$OUT_FILE" >/dev/null 2>&1
queue_get "71221" "test-host" "Ubuntu 22.04" "$OUT_FILE" >/dev/null 2>&1
check "H3 연속 일 없음 idleSeq" "$([ "$(kvs_field '.idleSeq')" = "2" ] && echo 0 || echo 1)" "2" "$(kvs_field '.idleSeq')" "idleSeq"
check "H3 noExecCount 누적" "$([ "$(kvs_field '.noExecCount')" = "3" ] && echo 0 || echo 1)" "3" "$(kvs_field '.noExecCount')" "noExecCount"
check "H3 pollSeq 계속 누적" "$([ "$(kvs_field '.pollSeq')" = "5" ] && echo 0 || echo 1)" "5" "$(kvs_field '.pollSeq')" "pollSeq"

# 다시 work → idleSeq 는 0 으로, noExecCount 는 유지
FAIL_TIMES=0; OK_HTTP="200"; OK_WRITE="$SCRIPT_JSON"
queue_get "71221" "test-host" "Ubuntu 22.04" "$OUT_FILE" >/dev/null 2>&1
check "H3 work 가 idleSeq 를 초기화" "$([ "$(kvs_field '.idleSeq')" = "0" ] && echo 0 || echo 1)" "0" "$(kvs_field '.idleSeq')" "idleSeq"
check "H3 work 는 noExecCount 를 늘리지 않음" "$([ "$(kvs_field '.noExecCount')" = "3" ] && echo 0 || echo 1)" "3" "$(kvs_field '.noExecCount')" "noExecCount"

# =============================================================================
# H5 — 기록 값의 필수 항목과 비밀값 배제
# =============================================================================
check "H5 lssn 기록" "$([ "$(kvs_field '.lssn')" = "71221" ] && echo 0 || echo 1)" "71221" "$(kvs_field '.lssn')" "lssn"
check "H5 hostname 기록" "$([ -n "$(kvs_field '.hostname')" ] && echo 0 || echo 1)" "non-empty" "$(kvs_field '.hostname')" "hostname"
check "H5 폴링 시각(ts) 기록" "$([ -n "$(kvs_field '.ts')" ] && echo 0 || echo 1)" "non-empty" "$(kvs_field '.ts')" "ts"
check "H5 ts 는 UTC ISO-8601" "$(printf '%s' "$(kvs_field '.ts')" | grep -qE '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$' && echo 0 || echo 1)" "ISO8601Z" "$(kvs_field '.ts')" "ts"
check "H5 미실행 건수(noExecCount) 기록" "$([ "$(kvs_field '.noExecCount')" -ge 0 ] 2>/dev/null && echo 0 || echo 1)" "number" "$(kvs_field '.noExecCount')" "noExecCount"
check "H5 durationMs 기록" "$([ "$(kvs_field '.durationMs')" -ge 0 ] 2>/dev/null && echo 0 || echo 1)" "number" "$(kvs_field '.durationMs')" "durationMs"
check "H5 비밀값(sk) 미포함" "$(printf '%s' "$KVS_VALUE" | grep -q 'dummy-sk-value' && echo 1 || echo 0)" "absent" "$(printf '%s' "$KVS_VALUE" | grep -c 'dummy-sk-value')" "skCount"
check "H5 큐 본문(ms_body) 미포함" "$(printf '%s' "$KVS_VALUE" | grep -q 'echo hi' && echo 1 || echo 0)" "absent" "$(printf '%s' "$KVS_VALUE" | grep -c 'echo hi')" "bodyCount"

# =============================================================================
# H4 — 하트비트 쓰기 실패가 폴링을 막지 않는다
# =============================================================================
KVS_PUT_FAIL=1
FAIL_TIMES=0; OK_HTTP="200"; OK_WRITE="$SCRIPT_JSON"
OUT_FILE="${TEST_TMP}/out5.sh"
queue_get "71221" "test-host" "Ubuntu 22.04" "$OUT_FILE" >/dev/null 2>&1
rc=$?
check "H4 쓰기 실패에도 queue_get rc=0" "$([ "$rc" = "0" ] && echo 0 || echo 1)" "0" "$rc" "rc"
check "H4 쓰기 실패에도 큐 본문은 정상 수신" "$([ "$(cat "$OUT_FILE" 2>/dev/null)" = "echo hi" ] && echo 0 || echo 1)" "echo hi" "$(cat "$OUT_FILE" 2>/dev/null)" "body"
# 폴링 실패 경로에서도 rc 가 보존된다
FAIL_TIMES=99; FAIL_EXIT=7; FAIL_HTTP="000"; FAIL_WRITE=""
queue_get "71221" "test-host" "Ubuntu 22.04" "$OUT_FILE" >/dev/null 2>&1
rc=$?
check "H4 쓰기 실패에도 오류 rc=1 보존" "$([ "$rc" = "1" ] && echo 0 || echo 1)" "1" "$rc" "rc"
KVS_PUT_FAIL=0

# =============================================================================
# H6 — 행을 만들 수 없는 경로에는 기록하지 않는다
# =============================================================================
FAIL_TIMES=0; OK_HTTP="200"; OK_WRITE="$SCRIPT_JSON"; KVS_CALLS=0; KVS_HB_CALLS=0
OUT_FILE="${TEST_TMP}/out6.sh"
queue_get "0" "test-host" "Ubuntu 22.04" "$OUT_FILE" >/dev/null 2>&1
check "H6 lssn=0 은 기록하지 않음" "$([ "$KVS_HB_CALLS" = "0" ] && echo 0 || echo 1)" "0" "$KVS_HB_CALLS" "hbCalls"

KVS_CALLS=0
queue_get "" "test-host" "Ubuntu 22.04" "$OUT_FILE" >/dev/null 2>&1
check "H6 lssn 없음은 기록하지 않음" "$([ "$KVS_HB_CALLS" = "0" ] && echo 0 || echo 1)" "0" "$KVS_HB_CALLS" "hbCalls"

# =============================================================================
# H7 — 이전 폴링이 남긴 출력 파일 때문에 work 로 오판되지 않는다
# =============================================================================
FAIL_TIMES=0; OK_HTTP="200"; OK_WRITE="$NO_QUEUE_JSON"
STALE_FILE="${TEST_TMP}/stale.sh"
printf 'echo stale-previous-script' > "$STALE_FILE"
queue_get "71221" "test-host" "Ubuntu 22.04" "$STALE_FILE" >/dev/null 2>&1
check "H7 잔여 파일 → work 오판 아님" "$([ "$(kvs_field '.result')" = "no_work" ] && echo 0 || echo 1)" "no_work" "$(kvs_field '.result')" "result"
check "H7 잔여 파일 내용 제거됨" "$([ ! -s "$STALE_FILE" ] && echo 0 || echo 1)" "empty" "$(cat "$STALE_FILE" 2>/dev/null)" "file"

# =============================================================================
# H8 — 상태 파일이 깨져도 계속 동작하고 카운터는 1 로 시작한다
# =============================================================================
STATE_FILE="${LOG_DIR}/cqe_poll_heartbeat_71221_agent.state"
printf 'poll_seq=not-a-number\nno_exec_count=@@@\nidle_seq=\n' > "$STATE_FILE"
FAIL_TIMES=0; OK_HTTP="200"; OK_WRITE="$SCRIPT_JSON"
queue_get "71221" "test-host" "Ubuntu 22.04" "$OUT_FILE" >/dev/null 2>&1
check "H8 깨진 상태 파일 → 카운터 1 로 시작" "$([ "$(kvs_field '.pollSeq')" = "1" ] && echo 0 || echo 1)" "1" "$(kvs_field '.pollSeq')" "pollSeq"
check "H8 깨진 상태 파일 → noExecCount 0" "$([ "$(kvs_field '.noExecCount')" = "0" ] && echo 0 || echo 1)" "0" "$(kvs_field '.noExecCount')" "noExecCount"

# =============================================================================
# H9 — 폴링 경로(caller)가 기록에 남고 상태 파일이 경로별로 분리된다
# =============================================================================
CQE_POLL_CALLER="gateway_probe"
FAIL_TIMES=0; OK_HTTP="200"; OK_WRITE="$NO_QUEUE_JSON"
queue_get "71221" "test-host" "Ubuntu 22.04" "$OUT_FILE" >/dev/null 2>&1
check "H9 caller 기록" "$([ "$(kvs_field '.caller')" = "gateway_probe" ] && echo 0 || echo 1)" "gateway_probe" "$(kvs_field '.caller')" "caller"
check "H9 경로별 상태 파일 분리" "$([ -f "${LOG_DIR}/cqe_poll_heartbeat_71221_gateway_probe.state" ] && echo 0 || echo 1)" "exists" "$([ -f "${LOG_DIR}/cqe_poll_heartbeat_71221_gateway_probe.state" ] && echo exists || echo missing)" "probeState"
check "H9 경로별 카운터 독립(1 로 시작)" "$([ "$(kvs_field '.pollSeq')" = "1" ] && echo 0 || echo 1)" "1" "$(kvs_field '.pollSeq')" "pollSeq"
unset CQE_POLL_CALLER

echo
echo "=== 요약: PASS=$PASS FAIL=$FAIL ==="
[ "$FAIL" = 0 ] && exit 0 || exit 1
