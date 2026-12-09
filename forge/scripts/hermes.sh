#!/usr/bin/env bash
# 把提示词通过 stdin 传给本机 Claude Code CLI，原样返回其输出。
# 提示词走 stdin 而非命令行参数，彻底避开引号/特殊字符转义问题。
#
# v2 加了四层限流保护（针对「请求次数多、成功率低」）：
#   1. 退避重试：429 / 529 / 5xx / 网络抖动，按 1s → 2s → 4s → 8s 递增，每次叠加随机抖动；
#      上游给了 Retry-After 就以它为准。认证失败、额度耗尽、请求体非法等一律不重试。
#   2. 并发闸门：槽位文件用 O_EXCL 语义原子抢占，限制同时运行的 claude 数量（默认 1，串行）；
#      排队有超时，进程崩溃留下的僵死槽位会被回收。
#   3. 频率闸门：两次请求启动之间强制最小间隔，避免一串任务在几秒内密集打出去。
#   4. 全局冷却：任一进程吃到 429，就把冷却截止时间写进共享状态文件，
#      其他进程在下一次尝试前一起退避——这是「失败请求同时重试再撞一次限流」的正解。
#
# 退出码：
#   0 成功   2 用法/输入错误   3 找不到 claude   4 限流重试耗尽
#   5 排队超时   6 上游非重试类错误   7 已有部分输出且失败（未重试）
#   8 单次调用超时
set -uo pipefail

CONTINUE=0
PROMPT_FILE=""
OUT_FORMAT=""
CWD=""
# 默认经轻量包装脚本调用，把 --add-dir 注入 CLI；如需绕过，设 CLAUDE_CODE_BIN=claude。
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CLAUDE_BIN="${CLAUDE_CODE_BIN:-$SCRIPT_DIR/claude-dirs.sh}"
NOISE='Claude Code ignored the certificate'
DRY_RUN=0

# ---- 限流旋钮（均可用环境变量覆盖）----
MAX_RETRIES="${FORGE_MAX_RETRIES:-4}"            # 首次失败后最多再试几次（覆盖 1/2/4/8 四档）
MAX_CONC="${FORGE_MAX_CONCURRENCY:-1}"           # 同时运行的 claude 进程数上限
MIN_INTERVAL="${FORGE_MIN_INTERVAL:-3}"          # 两次请求启动的最小间隔（秒）
QUEUE_TIMEOUT="${FORGE_QUEUE_TIMEOUT:-900}"      # 排队等槽位的上限（秒）
ATTEMPT_TIMEOUT="${FORGE_ATTEMPT_TIMEOUT:-0}"    # 单次调用超时（秒，0=不限）
MAX_DELAY_MS="${FORGE_MAX_DELAY_MS:-60000}"      # 单次退避上限
MAX_INLINE_WAIT="${FORGE_MAX_INLINE_WAIT:-120}"  # Retry-After 超过这个秒数就不再干等
RETRY_PARTIAL="${FORGE_RETRY_PARTIAL:-0}"        # 已产出部分结果时是否仍重试
STATE_DIR="${FORGE_STATE_DIR:-${TMPDIR:-/tmp}/forge-hermes}"

VERBOSE=0
EXTRA_ARGS=()
ADD_DIR_INPUT=""
SLOT_FILE=""
TMP_PROMPT=""
TMP_OUT=""
TMP_ERR=""

usage() {
  cat >&2 <<'USAGE'
Usage: hermes.sh [OPTIONS] < prompt.txt
       hermes.sh [OPTIONS] --prompt-file FILE

Options:
  --continue, -c        续接当前目录最近一次 Claude 会话
  --prompt-file FILE    从文件读提示词（否则从 stdin 读）
  --output-format FMT   透传给 claude，如 json
  --cwd DIR             先切到该目录再调用（影响 Claude 的项目上下文）
  --add-dir DIR         追加 Claude 可读目录（可重复；逗号/分号分隔亦可）

限流相关:
  --max-retries N       失败后最多重试次数（默认 4，对应 1/2/4/8 秒）
  --no-retry            关闭重试，失败即返回
  --max-concurrency N   同时运行的 claude 数量上限（默认 1，串行）
  --min-interval S      两次请求启动的最小间隔秒数（默认 3，0=不限）
  --queue-timeout S     排队等槽位的上限秒数（默认 900）
  --attempt-timeout S   单次调用超时秒数（默认 0=不限）
  --retry-partial       已有部分输出时也重试（默认不重试，避免重复执行）
  --fallback-model M    主模型过载时用 M 兜底（透传 claude，直接减少 529 失败）
  --max-budget-usd X    单次调用花费上限（透传 claude）
  --state-dir DIR       并发/冷却状态目录（默认 $TMPDIR/forge-hermes）
  --verbose, -v         打印每次重试、排队与退避信息
  --dry-run             只打印将要执行的命令与旋钮，不真正调用
  -h, --help            显示帮助

Env:
  CLAUDE_CODE_BIN       覆盖调用入口（默认 scripts/claude-dirs.sh；设 claude 可绕过包装）
  FORGE_ADD_DIRS        追加的可读目录，分号/逗号分隔（优先级低于 --add-dir）
  FORGE_REAL_CLAUDE_BIN 包装脚本内部调用的真正 claude 路径（默认 claude）
  FORGE_MAX_RETRIES / FORGE_MAX_CONCURRENCY / FORGE_MIN_INTERVAL /
  FORGE_QUEUE_TIMEOUT / FORGE_ATTEMPT_TIMEOUT / FORGE_MAX_DELAY_MS /
  FORGE_MAX_INLINE_WAIT / FORGE_RETRY_PARTIAL / FORGE_STATE_DIR
USAGE
  exit 2
}

need_num() {
  case "${2:-}" in
    ''|*[!0-9]*) echo "$1 需要一个非负整数，收到：${2:-空}" >&2; exit 2 ;;
  esac
}

log() {
  [ "$VERBOSE" -eq 1 ] || return 0
  printf '[hermes %(%H:%M:%S)T] %s\n' -1 "$*" >&2
}

# 纯 bash 取值，不 fork date：Windows 上每次命令替换约 300～700ms，重试时会被放大
now_ms() {
  local t="${EPOCHREALTIME:-}"
  if [ -n "$t" ]; then
    t="${t//[!0-9]/}"
    printf '%s' $(( t / 1000 ))
  else
    printf '%s' $(( $(date +%s) * 1000 ))
  fi
}

sleep_ms() {
  local ms="$1"
  [ "$ms" -le 0 ] && return 0
  sleep "$(printf '%d.%03d' $((ms / 1000)) $((ms % 1000)))" 2>/dev/null || sleep $(( (ms + 999) / 1000 ))
}

# ---------- 参数解析 ----------
while [ "$#" -gt 0 ]; do
  case "$1" in
    --continue|-c) CONTINUE=1; shift ;;
    --prompt-file) PROMPT_FILE="${2:-}"; shift 2 ;;
    --output-format) OUT_FORMAT="${2:-}"; shift 2 ;;
    --cwd) CWD="${2:-}"; shift 2 ;;
    --add-dir) ADD_DIR_INPUT="${ADD_DIR_INPUT:+$ADD_DIR_INPUT;}${2:-}"; shift 2 ;;
    --max-retries) need_num "$1" "${2:-}"; MAX_RETRIES="$2"; shift 2 ;;
    --no-retry) MAX_RETRIES=0; shift ;;
    --max-concurrency) need_num "$1" "${2:-}"; MAX_CONC="$2"; shift 2 ;;
    --min-interval) need_num "$1" "${2:-}"; MIN_INTERVAL="$2"; shift 2 ;;
    --queue-timeout) need_num "$1" "${2:-}"; QUEUE_TIMEOUT="$2"; shift 2 ;;
    --attempt-timeout) need_num "$1" "${2:-}"; ATTEMPT_TIMEOUT="$2"; shift 2 ;;
    --retry-partial) RETRY_PARTIAL=1; shift ;;
    --fallback-model) EXTRA_ARGS+=(--fallback-model "${2:-}"); shift 2 ;;
    --max-budget-usd) EXTRA_ARGS+=(--max-budget-usd "${2:-}"); shift 2 ;;
    --state-dir) STATE_DIR="${2:-}"; shift 2 ;;
    --verbose|-v) VERBOSE=1; shift ;;
    --dry-run) DRY_RUN=1; shift ;;
    -h|--help) usage ;;
    *) echo "unknown arg: $1" >&2; usage ;;
  esac
done

[ "$MAX_CONC" -ge 1 ] 2>/dev/null || { echo "--max-concurrency 必须 >= 1" >&2; exit 2; }

# --add-dir 命令行值优先于环境变量；包装脚本从 FORGE_ADD_DIRS 读取。
FORGE_ADD_DIRS="${FORGE_ADD_DIRS:-}"
if [ -n "$ADD_DIR_INPUT" ]; then
  FORGE_ADD_DIRS="$ADD_DIR_INPUT"
fi
export FORGE_ADD_DIRS

command -v "$CLAUDE_BIN" >/dev/null 2>&1 || {
  echo "claude not found in PATH (set CLAUDE_CODE_BIN to override)" >&2
  exit 3
}

# ---------- 提示词落地：stdin 只能读一次，存成文件后每次重试复用 ----------
mkdir -p "$STATE_DIR" || { echo "cannot create state dir: $STATE_DIR" >&2; exit 2; }
TMP_OUT="$STATE_DIR/out.$$"
TMP_ERR="$STATE_DIR/err.$$"

if [ -n "$PROMPT_FILE" ]; then
  [ -f "$PROMPT_FILE" ] || { echo "prompt file not found: $PROMPT_FILE" >&2; exit 2; }
  IN_FILE="$PROMPT_FILE"
else
  if [ -t 0 ]; then
    echo "no prompt on stdin; pipe text or use --prompt-file" >&2
    exit 2
  fi
  TMP_PROMPT="$STATE_DIR/prompt.$$"
  cat > "$TMP_PROMPT"
  IN_FILE="$TMP_PROMPT"
fi

[ -s "$IN_FILE" ] || { echo "empty prompt; nothing to send" >&2; exit 2; }

if [ -n "$CWD" ]; then
  cd "$CWD" || { echo "cannot cd to: $CWD" >&2; exit 2; }
fi

ARGS=(-p -)
[ "$CONTINUE" -eq 1 ] && ARGS+=(--continue)
[ -n "$OUT_FORMAT" ] && ARGS+=(--output-format "$OUT_FORMAT")
[ "${#EXTRA_ARGS[@]}" -gt 0 ] && ARGS+=("${EXTRA_ARGS[@]}")

# ---------- 并发闸门 ----------
release_slot() {
  [ -n "$SLOT_FILE" ] || return 0
  local owner=""
  [ -f "$SLOT_FILE" ] && owner=$(< "$SLOT_FILE")
  [ "$owner" = "$$" ] && unlink "$SLOT_FILE" 2>/dev/null
  SLOT_FILE=""
}

acquire_slot() {
  local deadline i pid announced=0
  deadline=$(( $(now_ms) + QUEUE_TIMEOUT * 1000 ))
  while :; do
    i=1
    while [ "$i" -le "$MAX_CONC" ]; do
      # set -C（noclobber）下重定向是原子的：谁先建成谁拿槽，不会两个进程同时拿到
      set -C
      if { printf '%s\n' "$$" > "$STATE_DIR/slot.$i"; } 2>/dev/null; then
        set +C
        SLOT_FILE="$STATE_DIR/slot.$i"
        return 0
      fi
      set +C
      # 槽位持有者已死（崩溃 / 被 Ctrl-C）→ 回收，别让一个僵死文件卡住后面所有任务
      pid=""
      [ -f "$STATE_DIR/slot.$i" ] && pid=$(< "$STATE_DIR/slot.$i")
      if [ -n "$pid" ] && [ "$pid" != "$$" ] && ! kill -0 "$pid" 2>/dev/null; then
        log "回收僵死槽位 slot.$i（pid $pid 已退出）"
        unlink "$STATE_DIR/slot.$i" 2>/dev/null
        continue
      fi
      i=$((i + 1))
    done

    if [ "$(now_ms)" -ge "$deadline" ]; then
      echo "排队超时（${QUEUE_TIMEOUT}s）：并发上限 $MAX_CONC 的槽位一直被占用。用 --max-concurrency 调大，或稍后再试。" >&2
      exit 5
    fi
    if [ "$VERBOSE" -eq 1 ] && [ "$announced" -eq 0 ]; then
      echo "[hermes] 并发已满（$MAX_CONC），进入队列等待…" >&2
      announced=1
    fi
    # 轮询也带抖动，避免所有排队进程同一刻醒来抢同一把锁
    sleep_ms $(( 300 + RANDOM % 400 ))
  done
}

# ---------- 频率闸门 ----------
throttle() {
  [ "$MIN_INTERVAL" -gt 0 ] || return 0
  local f="$STATE_DIR/last_start" last now gap need
  now=$(now_ms)
  last=""
  [ -f "$f" ] && last=$(< "$f")
  case "$last" in ''|*[!0-9]*) last=0 ;; esac
  need=$(( MIN_INTERVAL * 1000 + RANDOM % 800 ))
  if [ "$last" -gt 0 ]; then
    gap=$(( now - last ))
    if [ "$gap" -lt "$need" ]; then
      log "频率闸门：再等 $(( (need - gap) / 1000 ))s 才启动"
      sleep_ms $(( need - gap ))
    fi
  fi
  printf '%s\n' "$(now_ms)" > "$f" 2>/dev/null
}

# ---------- 全局冷却 ----------
set_cooldown() {
  local ms="$1"
  [ "$ms" -gt 0 ] || return 0
  printf '%s\n' $(( $(now_ms) + ms )) > "$STATE_DIR/cooldown" 2>/dev/null
}

cooldown_wait() {
  local f="$STATE_DIR/cooldown" until now remain
  [ -f "$f" ] || return 0
  until=$(< "$f")
  case "$until" in ''|*[!0-9]*) return 0 ;; esac
  now=$(now_ms)
  remain=$(( until - now ))
  [ "$remain" -le 0 ] && return 0
  if [ "$remain" -gt $(( MAX_INLINE_WAIT * 1000 )) ]; then
    log "全局冷却剩余 $((remain / 1000))s，超过内联等待上限，不再阻塞"
    return 0
  fi
  log "全局冷却中，等待 $((remain / 1000))s"
  sleep_ms "$remain"
}

# ---------- 退避：1s → 2s → 4s → 8s，+0～33% 抖动 +0～250ms 小抖动 ----------
backoff_ms() {
  local a="$1" base
  base=$(( 1000 << (a - 1) ))
  [ "$base" -gt "$MAX_DELAY_MS" ] && base="$MAX_DELAY_MS"
  printf '%s' $(( base + RANDOM % (base / 3 + 1) + RANDOM % 250 ))
}

# ---------- 错误分类：只重试「请求根本没被执行」那类 ----------
# 出参：RETRYABLE(0/1) REASON RETRY_AFTER(秒) UNKNOWN(0/1)
classify() {
  local rc="$1" errtxt="$2" outbytes="$3"
  RETRYABLE=0; REASON=""; RETRY_AFTER=""; UNKNOWN=0
  shopt -s nocasematch

  if [ "$rc" -eq 124 ]; then
    RETRYABLE=1; REASON="单次调用超时"; shopt -u nocasematch; return
  fi

  # 先判不可重试类：这些重试只是白烧额度，问题不会自己好
  if [[ "$errtxt" =~ invalid_api_key|authentication_error|not\ logged\ in|credit\ balance|insufficient_quota|quota\ exceeded|prompt\ is\ too\ long|context_length|invalid_request_error|oauth ]]; then
    REASON="不可重试的上游错误（认证 / 额度 / 请求体）"; shopt -u nocasematch; return
  fi
  if [[ "$errtxt" =~ usage\ limit|resets\ at|rate\ limit.*(weekly|daily|month) ]]; then
    REASON="订阅用量周期上限已到，需等窗口重置"; shopt -u nocasematch; return
  fi

  if [[ "$errtxt" =~ 429|too\ many\ requests|rate_limit|rate\ limit ]]; then
    RETRYABLE=1; REASON="限流 429"
  elif [[ "$errtxt" =~ 529|overloaded ]]; then
    RETRYABLE=1; REASON="上游过载 529"
  elif [[ "$errtxt" =~ 500|502|503|504|server_error|api_error|econnreset|etimedout|socket\ hang\ up|fetch\ failed|connection\ (reset|refused) ]]; then
    RETRYABLE=1; REASON="上游或网络临时故障"
  else
    RETRYABLE=1; UNKNOWN=1; REASON="未识别的失败（仅重试 1 次）"
  fi

  # 上游的 Retry-After 比我们猜的准
  if [[ "$errtxt" =~ retry-after:?[[:space:]]*([0-9]+) ]]; then
    RETRY_AFTER="${BASH_REMATCH[1]}"
  elif [[ "$errtxt" =~ retry[[:space:]]+after[[:space:]]+([0-9]+) ]]; then
    RETRY_AFTER="${BASH_REMATCH[1]}"
  fi
  shopt -u nocasematch

  # 已经有输出还重试，等于让 Claude 把已执行的改动再做一遍——默认不干
  if [ "$RETRYABLE" -eq 1 ] && [ "$outbytes" -gt 0 ] && [ "$RETRY_PARTIAL" != "1" ]; then
    RETRYABLE=0
    REASON="$REASON；但已有部分输出，为避免重复执行不再重试（可加 --retry-partial 强制）"
  fi
}

emit_err() {
  local e="" line
  [ -s "$TMP_ERR" ] || return 0
  e=$(< "$TMP_ERR")
  [ -n "$e" ] || return 0
  if [[ "$e" == *"$NOISE"* ]]; then
    while IFS= read -r line; do
      [[ "$line" == *"$NOISE"* ]] || printf '%s\n' "$line" >&2
    done <<< "$e"
  else
    printf '%s\n' "$e" >&2
  fi
}

cleanup() {
  release_slot
  [ -n "$TMP_PROMPT" ] && unlink "$TMP_PROMPT" 2>/dev/null
  [ -n "$TMP_OUT" ] && unlink "$TMP_OUT" 2>/dev/null
  [ -n "$TMP_ERR" ] && unlink "$TMP_ERR" 2>/dev/null
  return 0
}
trap cleanup EXIT INT TERM

if [ "$DRY_RUN" -eq 1 ]; then
  printf '%s %s\n' "$CLAUDE_BIN" "${ARGS[*]}"
  if [ -n "$FORGE_ADD_DIRS" ]; then
    printf 'add-dirs: %s (经 %s 注入 --add-dir)\n' "$FORGE_ADD_DIRS" "$CLAUDE_BIN"
  else
    printf 'add-dirs: (无，透传不注入)\n'
  fi
  printf 'knobs: max_retries=%s max_conc=%s min_interval=%ss queue_timeout=%ss attempt_timeout=%ss\n' \
    "$MAX_RETRIES" "$MAX_CONC" "$MIN_INTERVAL" "$QUEUE_TIMEOUT" "$ATTEMPT_TIMEOUT"
  printf 'prompt: %s bytes\n' "$(wc -c < "$IN_FILE" | tr -d ' ')"
  exit 0
fi

# ---------- 主循环 ----------
attempt=0
max_attempts=$(( MAX_RETRIES + 1 ))
final_rc=0
last_reason=""

while :; do
  attempt=$(( attempt + 1 ))
  cooldown_wait
  acquire_slot
  throttle
  # 拿到槽位后再看一次冷却：排队期间同伴吃到的 429 也要算在我们头上
  cooldown_wait

  : > "$TMP_OUT"
  : > "$TMP_ERR"
  log "第 $attempt/$max_attempts 次派发"

  if [ "$ATTEMPT_TIMEOUT" -gt 0 ]; then
    timeout "$ATTEMPT_TIMEOUT" "$CLAUDE_BIN" "${ARGS[@]}" < "$IN_FILE" > "$TMP_OUT" 2> "$TMP_ERR"
    rc=$?
  else
    "$CLAUDE_BIN" "${ARGS[@]}" < "$IN_FILE" > "$TMP_OUT" 2> "$TMP_ERR"
    rc=$?
  fi

  release_slot

  if [ "$rc" -eq 0 ]; then
    final_rc=0
    break
  fi

  outbytes=0
  [ -s "$TMP_OUT" ] && outbytes=1
  errtxt=""
  [ -s "$TMP_ERR" ] && errtxt=$(< "$TMP_ERR")
  classify "$rc" "$errtxt" "$outbytes"
  last_reason="$REASON"

  # 未知错误只额外试一次；确定不可重试的直接收场
  [ "$UNKNOWN" -eq 1 ] && [ "$attempt" -ge 2 ] && RETRYABLE=0

  if [ "$RETRYABLE" -ne 1 ] || [ "$attempt" -ge "$max_attempts" ]; then
    final_rc="$rc"
    break
  fi

  if [ -n "$RETRY_AFTER" ]; then
    if [ "$RETRY_AFTER" -gt "$MAX_INLINE_WAIT" ]; then
      echo "上游要求等待 ${RETRY_AFTER}s，超过内联等待上限 ${MAX_INLINE_WAIT}s，不再干等。原因：$REASON" >&2
      final_rc=4
      break
    fi
    delay=$(( RETRY_AFTER * 1000 + RANDOM % 800 ))
    printf '[hermes] %s，按 Retry-After 等待 %d.%03ds\n' "$REASON" $((delay / 1000)) $((delay % 1000)) >&2
  else
    delay=$(backoff_ms "$attempt")
    printf '[hermes] %s，退避 %d.%03ds 后重试（第 %s/%s 次）\n' "$REASON" $((delay / 1000)) $((delay % 1000)) "$attempt" "$MAX_RETRIES" >&2
  fi

  # 冷却写进共享文件：同一批失败的其他进程下次尝试前也会跟着退避，不会集体再撞墙
  set_cooldown "$delay"
  sleep_ms "$delay"
done

emit_err

if [ "$final_rc" -eq 0 ]; then
  cat "$TMP_OUT" 2>/dev/null
  exit 0
fi

if [ "$final_rc" -eq 4 ] || { [ "$RETRYABLE" -eq 1 ] && [ "$attempt" -ge "$max_attempts" ]; }; then
  echo "[hermes] 已重试 $MAX_RETRIES 次仍失败（最后一次：$last_reason）。停止，不再继续撞限流。" >&2
  [ -s "$TMP_OUT" ] && cat "$TMP_OUT"
  exit 4
fi

if [ -s "$TMP_OUT" ]; then
  cat "$TMP_OUT"
  exit 7
fi

echo "[hermes] 失败：$last_reason" >&2
exit 6
