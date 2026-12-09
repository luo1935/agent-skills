#!/usr/bin/env bash
# claude-dirs.sh — 轻量包装：把 FORGE_ADD_DIRS 声明的目录注入 claude --add-dir。
# 通常由 hermes.sh 通过 CLAUDE_CODE_BIN 自动调用，一般无需手动执行。
# 底层真实 CLI 用 FORGE_REAL_CLAUDE_BIN 覆盖（默认 claude），避免与 hermes.sh 的
# CLAUDE_CODE_BIN 形成循环指向。
set -uo pipefail

REAL_BIN="${FORGE_REAL_CLAUDE_BIN:-claude}"
RAW="${FORGE_ADD_DIRS:-}"
ADD_DIRS=()

# 分号/逗号分隔（Windows 路径含冒号，故不用冒号）；兼容换行分隔。
NORMALIZED="${RAW//,/$'\n'}"
NORMALIZED="${NORMALIZED//;/$'\n'}"
while IFS= read -r part; do
  part="${part#"${part%%[![:space:]]*}"}"
  part="${part%"${part##*[![:space:]]}"}"
  [ -z "$part" ] && continue
  if [ ! -d "$part" ]; then
    printf '[claude-dirs] 跳过不存在的目录：%s\n' "$part" >&2
    continue
  fi
  ADD_DIRS+=("$part")
done <<< "$NORMALIZED"

if ! command -v "$REAL_BIN" >/dev/null 2>&1; then
  echo "claude not found in PATH (set FORGE_REAL_CLAUDE_BIN to override)" >&2
  exit 127
fi

if [ "${#ADD_DIRS[@]}" -gt 0 ]; then
  exec "$REAL_BIN" --add-dir "${ADD_DIRS[@]}" "$@"
fi
exec "$REAL_BIN" "$@"
