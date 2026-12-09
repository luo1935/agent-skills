#!/usr/bin/env bash
# 把提示词通过 stdin 传给本机 Claude Code CLI，原样返回其输出。
# 提示词走 stdin 而非命令行参数，彻底避开引号/特殊字符转义问题。
set -uo pipefail

CONTINUE=0
PROMPT_FILE=""
OUT_FORMAT=""
CWD=""
CLAUDE_BIN="${CLAUDE_CODE_BIN:-claude}"
NOISE='Claude Code ignored the certificate'

usage() {
  cat >&2 <<'USAGE'
Usage: ask_claude.sh [OPTIONS] < prompt.txt
       ask_claude.sh [OPTIONS] --prompt-file FILE

Options:
  --continue, -c        续接当前目录最近一次 Claude 会话
  --prompt-file FILE    从文件读提示词（否则从 stdin 读）
  --output-format FMT   透传给 claude，如 json
  --cwd DIR             先切到该目录再调用（影响 Claude 的项目上下文）
  -h, --help            显示帮助

Env:
  CLAUDE_CODE_BIN       覆盖 claude 可执行文件路径
USAGE
  exit 2
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --continue|-c) CONTINUE=1; shift ;;
    --prompt-file) PROMPT_FILE="${2:-}"; shift 2 ;;
    --output-format) OUT_FORMAT="${2:-}"; shift 2 ;;
    --cwd) CWD="${2:-}"; shift 2 ;;
    -h|--help) usage ;;
    *) echo "unknown arg: $1" >&2; usage ;;
  esac
done

command -v "$CLAUDE_BIN" >/dev/null 2>&1 || {
  echo "claude not found in PATH (set CLAUDE_CODE_BIN to override)" >&2
  exit 3
}

if [ -n "$PROMPT_FILE" ]; then
  [ -f "$PROMPT_FILE" ] || { echo "prompt file not found: $PROMPT_FILE" >&2; exit 2; }
elif [ -t 0 ]; then
  echo "no prompt on stdin; pipe text or use --prompt-file" >&2
  exit 2
fi

if [ -n "$CWD" ]; then
  cd "$CWD" || { echo "cannot cd to: $CWD" >&2; exit 2; }
fi

ARGS=(-p -)
[ "$CONTINUE" -eq 1 ] && ARGS+=(--continue)
[ -n "$OUT_FORMAT" ] && ARGS+=(--output-format "$OUT_FORMAT")

# 用进程替换过滤 stderr 中的证书噪音，保留真实错误。
# 不用 mktemp+rm 清理临时文件：那会触发宿主对 rm 的安全拦截告警。
if [ -n "$PROMPT_FILE" ]; then
  "$CLAUDE_BIN" "${ARGS[@]}" < "$PROMPT_FILE" 2> >(grep -v "$NOISE" >&2)
else
  "$CLAUDE_BIN" "${ARGS[@]}" 2> >(grep -v "$NOISE" >&2)
fi
exit $?
