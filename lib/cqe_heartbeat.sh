#!/bin/bash
# giipAgent CQE 폴링 하트비트 라이브러리 (giip #7235, 단위 2 — Linux 폴링 하트비트)
#
# 목적 ─────────────────────────────────────────────────────────────────────
#   "에이전트가 죽었다"와 "실행할 일이 없다"를 즉시 구분할 수 있게 한다.
#   큐를 폴링할 때마다 — 실행이 없어도 — tKVS 에 폴링 흔적을 남긴다.
#   이 기록이 있으면:
#     · 최근 행이 없다        → 폴링이 돌지 않고 있다(사망·정지·스케줄러 중단)
#     · 행이 있고 result=no_work → 살아 있지만 실행할 일이 없다
#     · 행이 있고 result=error   → 살아 있지만 폴링이 실패하고 있다
#
# KVS 행 형태 (기존 kvs_put 경로를 그대로 쓴다) ───────────────────────────
#   kType   = 'lssn'
#   kKey    = <lssn>
#   kFactor = 'cqe_poll_heartbeat'
#
#   값 형식 (JSON):
#   {"event":"poll","ts":"2026-12-04T04:12:33Z","lssn":71221,"hostname":"cctrank03",
#    "result":"no_work","pollSeq":128,"noExecCount":97,"idleSeq":12,
#    "durationMs":412,"caller":"agent","version":"3.00"}
#
#   event        "poll" 고정
#   ts           폴링 시각 (UTC ISO-8601)
#   lssn         서버 번호
#   hostname     호스트명
#   result       "work"(실행 대상을 받음) | "no_work"(폴링했으나 일 없음) | "error"(폴링 실패)
#   pollSeq      이 호스트의 누적 폴링 횟수 (상태 파일 기준, 에이전트 재시작 시 1 로 시작)
#   noExecCount  누적 "일 없음" 폴링 횟수 — 폴링 실패(error)는 세지 않는다
#   idleSeq      연속 "일 없음" 폴링 횟수 — work 나 error 가 끼면 0 으로 초기화된다
#   durationMs   폴링 소요 시간
#   caller       폴링 경로 구분 ("agent" 기본, 진단 도구 등이 다른 값)
#   version      에이전트 버전
#
# 왜 cqe_exec_log(giipAgentWin #6993) 와 별도 factor 인가 ─────────────────
#   cqe_exec_log 는 "실행이 일어났을 때"만 쌓인다. 폴링 하트비트는 1분 주기로
#   계속 쌓이므로 같은 factor 에 섞으면 KVS 조회(recent 30행) 창에서 실행
#   이벤트가 밀려나 보이지 않게 된다. 분리하면 각 조회 창이 자기 목적의 행만
#   보여준다. 조회 경로는 둘 다 기존 KVS API(KVSList) 그대로다.
#
# 쓰기 실패 격리 ─────────────────────────────────────────────────────────
#   하트비트 쓰기는 폴링을 막지 않는다. 실패하면 로컬 로그에만 남긴다
#   (giipAgentWin #6993 의 CqeExecLog 와 동일한 원칙).
#
# 포함하지 않는 것: sk·ak 등 비밀값, 큐 본문(ms_body), 스크립트 내용.

CQE_HEARTBEAT_FACTOR="cqe_poll_heartbeat"

# 현재 시각(밀리초). GNU date 의 %3N 을 쓰되, 지원하지 않는 환경(예: BSD date)에서는
# 초 단위로 내려앉는다 —밀리초 단위 정확도는 필요 없고 "얼마나 걸렸나" 만 알면 된다.
cqe_hb_now_ms() {
	local ms
	ms=$(date +%s%3N 2>/dev/null)
	case "$ms" in
		''|*[!0-9]*) ms="" ;;
	esac
	if [ -n "$ms" ]; then
		printf '%s' "$ms"
	else
		printf '%s' "$(( $(date +%s) * 1000 ))"
	fi
}

# 상태 파일을 둘 디렉터리. 에이전트 로그 디렉터리(LOG_DIR)를 우선 쓰고,
# 없으면 스크립트 위치 옆 log/, 그것도 없으면 /tmp.
cqe_heartbeat_state_dir() {
	local d="${LOG_DIR:-}"
	[ -z "$d" ] && d="${SCRIPT_DIR:+$SCRIPT_DIR/log}"
	[ -z "$d" ] && d="/tmp"
	mkdir -p "$d" 2>/dev/null || d="/tmp"
	printf '%s' "$d"
}

# 상태 파일 경로. 폴링 경로(caller)를 이름에 넣어, 같은 lssn 을 에이전트 폴링과
# 진단 프로브가 함께 세는 일이 없게 한다(진단 프로브는 원격 서버 lssn 을 쓴다).
cqe_heartbeat_state_file() {
	local lssn="$1" caller="$2"
	local safe_caller
	safe_caller=$(printf '%s' "$caller" | tr -cd 'a-zA-Z0-9_' 2>/dev/null)
	[ -z "$safe_caller" ] && safe_caller="agent"
	printf '%s/cqe_poll_heartbeat_%s_%s.state' "$(cqe_heartbeat_state_dir)" "$lssn" "$safe_caller"
}

# 상태 읽기. 결과는 전역 변수에 담는다(CQE_HB_POLL_SEQ / NOEXEC / IDLE).
# 파일이 없거나 값이 숫자가 아니면 0 으로 시작한다(에이전트 재시작과 같은 뜻).
cqe_heartbeat_load_state() {
	local f="$1"
	local v
	CQE_HB_POLL_SEQ=0
	CQE_HB_NOEXEC=0
	CQE_HB_IDLE=0
	[ -f "$f" ] || return 0

	v=$(grep -E '^poll_seq=' "$f" 2>/dev/null | head -1 | cut -d= -f2)
	case "$v" in ''|*[!0-9]*) ;; *) CQE_HB_POLL_SEQ="$v" ;; esac
	v=$(grep -E '^no_exec_count=' "$f" 2>/dev/null | head -1 | cut -d= -f2)
	case "$v" in ''|*[!0-9]*) ;; *) CQE_HB_NOEXEC="$v" ;; esac
	v=$(grep -E '^idle_seq=' "$f" 2>/dev/null | head -1 | cut -d= -f2)
	case "$v" in ''|*[!0-9]*) ;; *) CQE_HB_IDLE="$v" ;; esac
	return 0
}

# 상태 저장. 임시 파일에 쓴 뒤 mv 하므로, 읽는 쪽이 중간 상태를 보지 않는다.
cqe_heartbeat_save_state() {
	local f="$1"
	local tmp="${f}.tmp.$$"
	{
		echo "poll_seq=${CQE_HB_POLL_SEQ}"
		echo "no_exec_count=${CQE_HB_NOEXEC}"
		echo "idle_seq=${CQE_HB_IDLE}"
	} > "$tmp" 2>/dev/null || return 1
	mv -f "$tmp" "$f" 2>/dev/null || { rm -f "$tmp" 2>/dev/null; return 1; }
	return 0
}

# 하트비트 1건 기록.
# Usage: cqe_poll_heartbeat <lssn> <result> [duration_ms] [caller]
#   result: work | no_work | error
# 반환값: 항상 0 — 하트비트 쓰기 실패가 폴링 결과를 바꾸면 안 된다.
cqe_poll_heartbeat() {
	local lssn="${1:-}"
	local result="${2:-error}"
	local duration_ms="${3:-0}"
	local caller="${4:-agent}"

	# 서버가 등록되지 않은 경로(lssn 없음/0)는 행을 만들 수 없다 — 아무것도 하지 않는다.
	case "$lssn" in
		''|*[!0-9]*) return 0 ;;
	esac
	[ "$lssn" -eq 0 ] && return 0

	case "$duration_ms" in
		''|*[!0-9]*) duration_ms=0 ;;
	esac

	local state_file
	state_file="$(cqe_heartbeat_state_file "$lssn" "$caller")"

	cqe_heartbeat_load_state "$state_file"

	CQE_HB_POLL_SEQ=$(( CQE_HB_POLL_SEQ + 1 ))
	case "$result" in
		work)
			# 실행 대상을 받았으면 연속 대기 횟수는 끊긴다
			CQE_HB_IDLE=0
			;;
		no_work)
			# 살아 있지만 일이 없는 경우만 "미실행" 으로 센다
			CQE_HB_NOEXEC=$(( CQE_HB_NOEXEC + 1 ))
			CQE_HB_IDLE=$(( CQE_HB_IDLE + 1 ))
			;;
		error)
			# 폴링 실패는 연속 대기를 끊는다(계속 살아 있다고 말할 수 없다)
			CQE_HB_IDLE=0
			;;
	esac

	# 상태 저장 실패는 무시한다 — 하트비트 행이 더 중요하다.
	cqe_heartbeat_save_state "$state_file" 2>/dev/null || true

	# kvs_put 이 없는 환경(라이브러리를 못 읽은 셸)에서는 조용히 끝낸다.
	command -v kvs_put >/dev/null 2>&1 || return 0

	local ts host version kvalue
	ts=$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null)
	[ -z "$ts" ] && ts=$(date +%Y-%m-%dT%H:%M:%S 2>/dev/null)
	host=$(hostname 2>/dev/null || echo "")
	version="${sv:-unknown}"

	kvalue=$(jq -n \
		--arg event "poll" \
		--arg ts "$ts" \
		--argjson lssn "$lssn" \
		--arg hostname "$host" \
		--arg result "$result" \
		--argjson pollSeq "$CQE_HB_POLL_SEQ" \
		--argjson noExecCount "$CQE_HB_NOEXEC" \
		--argjson idleSeq "$CQE_HB_IDLE" \
		--argjson durationMs "$duration_ms" \
		--arg caller "$caller" \
		--arg version "$version" \
		'{
			event: $event,
			ts: $ts,
			lssn: $lssn,
			hostname: $hostname,
			result: $result,
			pollSeq: $pollSeq,
			noExecCount: $noExecCount,
			idleSeq: $idleSeq,
			durationMs: $durationMs,
			caller: $caller,
			version: $version
		}' 2>/dev/null)

	[ -z "$kvalue" ] && return 0

	# 쓰기 실패는 폴링을 막지 않는다. 성공 메시지는 쓰기가 성공했을 때만
	# (kvs_put 이 RstVal=200 일 때만 조용히 성공 처리하므로 별도 성공 로그를
	# 남기지 않는다 — 중복 노이즈 방지).
	if ! kvs_put "lssn" "$lssn" "$CQE_HEARTBEAT_FACTOR" "$kvalue"; then
		if command -v log_message >/dev/null 2>&1; then
			log_message "WARN" "CQE poll heartbeat write failed (lssn=${lssn}, result=${result})"
		fi
	fi

	return 0
}

export -f cqe_hb_now_ms cqe_heartbeat_state_dir cqe_heartbeat_state_file \
	cqe_heartbeat_load_state cqe_heartbeat_save_state cqe_poll_heartbeat
