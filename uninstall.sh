#!/usr/bin/env bash
# claude-token-monitor 卸载脚本
set -euo pipefail
export LC_ALL=en_US.UTF-8

CLAUDE_DIR="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
HOOKS_DIR="$CLAUDE_DIR/hooks"
TOKEN_DIR="$CLAUDE_DIR/token-usage"
SETTINGS="$CLAUDE_DIR/settings.json"

GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
info() { echo -e "${GREEN}[✓]${NC} $*"; }
warn() { echo -e "${YELLOW}[!]${NC} $*"; }

echo ""
echo "═══════════════════════════════════════════"
echo "  Claude Code Token Monitor — 卸载程序"
echo "═══════════════════════════════════════════"
echo ""

# ── 1. 删除脚本文件 ───────────────────────────────────────────
for f in "$HOOKS_DIR/token-session.sh" "$HOOKS_DIR/token-monitor.sh" "$TOKEN_DIR/statusline.sh"; do
    if [ -f "$f" ]; then
        rm "$f"
        info "已删除: $f"
    else
        warn "文件不存在，跳过: $f"
    fi
done

# ── 2. 从 settings.json 移除相关配置 ─────────────────────────
if [ ! -f "$SETTINGS" ]; then
    warn "未找到 $SETTINGS，跳过配置清理"
else
    BACKUP="${SETTINGS}.bak.$(date +%Y%m%d%H%M%S)"
    cp "$SETTINGS" "$BACKUP"
    info "已备份 settings.json → $BACKUP"

    python3 - "$SETTINGS" << 'PYEOF'
import json, sys

path = sys.argv[1]
with open(path, encoding='utf-8') as f:
    s = json.load(f)

changed = []

SESSION_CMD = "bash ~/.claude/hooks/token-session.sh"
STOP_CMD    = "bash ~/.claude/hooks/token-monitor.sh"
STATUS_CMD  = "bash ~/.claude/token-usage/statusline.sh"

# 移除 SessionStart hook
for group in s.get("hooks", {}).get("SessionStart", []):
    before = len(group.get("hooks", []))
    group["hooks"] = [h for h in group.get("hooks", [])
                      if SESSION_CMD not in h.get("command", "")]
    if len(group["hooks"]) < before:
        changed.append("SessionStart hook")

# 移除 Stop hook
for group in s.get("hooks", {}).get("Stop", []):
    before = len(group.get("hooks", []))
    group["hooks"] = [h for h in group.get("hooks", [])
                      if STOP_CMD not in h.get("command", "")]
    if len(group["hooks"]) < before:
        changed.append("Stop hook")

# 移除 statusLine（仅当是本插件写入的）
if STATUS_CMD in s.get("statusLine", {}).get("command", ""):
    del s["statusLine"]
    changed.append("statusLine")

with open(path, 'w', encoding='utf-8') as f:
    json.dump(s, f, ensure_ascii=False, indent=2)
    f.write('\n')

if changed:
    for c in changed:
        print(f"[✓] 已移除: {c}")
else:
    print("[!] settings.json 中未找到相关配置，无需变更")
PYEOF
fi

echo ""
warn "历史数据目录未删除: ~/.claude/token-usage/"
warn "如需清理，请手动执行: rm -rf ~/.claude/token-usage/"
echo ""
echo "══════════════════════════════════════"
echo "  卸载完成，重启 Claude Code 生效"
echo "══════════════════════════════════════"
echo ""
