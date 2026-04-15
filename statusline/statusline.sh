#!/usr/bin/env bash
# statusLine 包装脚本：claude-hud + token 用量
# Claude Code 通过 stdin 传入 JSON（含 transcript_path、rate_limits 等）
set -uo pipefail

TOKEN_DIR="$HOME/.claude/token-usage"
NODE_BIN=$(command -v node 2>/dev/null \
    || ls "$HOME/.nvm/versions/node"/*/bin/node 2>/dev/null | sort -t/ -k7,7V | tail -1 \
    || echo "")

# 读取 Claude Code 传入的 stdin（保存到临时文件，供 claude-hud 和 token 解析共用）
STDIN_TMP=$(mktemp /tmp/statusline-stdin.XXXXXX)
trap 'rm -f "$STDIN_TMP"' EXIT
cat > "$STDIN_TMP"

# ── 1. 获取 claude-hud 输出（透传 stdin）─────────────────
get_hud() {
    local plugin_dir
    plugin_dir=$(ls -d "${CLAUDE_CONFIG_DIR:-$HOME/.claude}"/plugins/cache/claude-hud/claude-hud/*/ 2>/dev/null \
        | awk -F/ '{ print $(NF-1) "\t" $0 }' \
        | sort -t. -k1,1n -k2,2n -k3,3n -k4,4n \
        | tail -1 | cut -f2-)
    [ -z "$plugin_dir" ] && return
    [ -z "$NODE_BIN" ] && return
    # 透传 stdin 给 claude-hud
    cat "$STDIN_TMP" | "$NODE_BIN" "${plugin_dir}dist/index.js" 2>/dev/null || true
}

HUD=$(get_hud || true)

# ── 2. 获取 token 统计（从 stdin 的 transcript_path 读取）──
get_token_str() {
    # 优先从 stdin JSON 取 transcript_path
    local transcript_path
    transcript_path=$(jq -r '.transcript_path // empty' "$STDIN_TMP" 2>/dev/null)

    # 回退：从 current.json 取 session_id，再 find JSONL
    if [ -z "$transcript_path" ] || [ ! -f "$transcript_path" ]; then
        local session_id
        session_id=$(jq -r '.session_id // empty' "$TOKEN_DIR/current.json" 2>/dev/null)
        [[ ! "$session_id" =~ ^[a-zA-Z0-9_-]+$ ]] && return
        transcript_path=$(find "$HOME/.claude/projects" -name "${session_id}.jsonl" -type f 2>/dev/null | head -1)
    fi

    [ -z "$transcript_path" ] || [ ! -f "$transcript_path" ] && return

    python3 - "$transcript_path" 2>/dev/null << 'PYEOF'
import json, sys

f_path = sys.argv[1]
ti = to = cr = cw = 0
with open(f_path, encoding='utf-8') as f:
    for line in f:
        line = line.strip()
        if not line: continue
        try:
            e = json.loads(line)
            u = e.get('message', {}).get('usage', {})
            if u and e.get('message', {}).get('role') == 'assistant':
                ti += u.get('input_tokens', 0)
                to += u.get('output_tokens', 0)
                cr += u.get('cache_read_input_tokens', 0)
                cw += u.get('cache_creation_input_tokens', 0)
        except (json.JSONDecodeError, ValueError, TypeError, KeyError):
            pass

def fmt(n):
    return f"{n/1000:.1f}k" if n >= 1000 else str(n)

actual = ti + to
print(f"token消耗【实{fmt(actual)} ↑{fmt(ti)} ↓{fmt(to)}】【 缓存命中{fmt(cr)}创建{fmt(cw)}】")
PYEOF
}

TOKEN_STR=$(get_token_str || true)

# ── 3. 拼接输出 ─────────────────────────────────────────
if [ -n "$TOKEN_STR" ] && [ -n "$HUD" ]; then
    echo "${HUD} | ${TOKEN_STR}"
elif [ -n "$TOKEN_STR" ]; then
    echo "$TOKEN_STR"
else
    echo "${HUD:-}"
fi
