#!/usr/bin/env bash
set -uo pipefail
export LC_ALL=en_US.UTF-8

INPUT=$(cat)
SESSION_ID=$(echo "$INPUT" | jq -r '.session_id // empty' 2>/dev/null)
[ -z "$SESSION_ID" ] && exit 0

STARTED_AT=$(echo "$INPUT" | jq -r '.timestamp // empty' 2>/dev/null)
[ -z "$STARTED_AT" ] && STARTED_AT=$(date -u +"%Y-%m-%dT%H:%M:%SZ")

TOKEN_DIR="$HOME/.claude/token-usage"
mkdir -p "$TOKEN_DIR"

printf '{"session_id":"%s","started_at":"%s"}\n' \
  "$SESSION_ID" "$STARTED_AT" > "$TOKEN_DIR/current.json"

exit 0
