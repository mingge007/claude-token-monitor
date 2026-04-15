#!/usr/bin/env bash
# claude-token-monitor 安装脚本
set -euo pipefail
export LC_ALL=en_US.UTF-8

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CLAUDE_DIR="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
HOOKS_DIR="$CLAUDE_DIR/hooks"
TOKEN_DIR="$CLAUDE_DIR/token-usage"
SETTINGS="$CLAUDE_DIR/settings.json"

GREEN='\033[0;32m'; YELLOW='\033[1;33m'; RED='\033[0;31m'; NC='\033[0m'
info()  { echo -e "${GREEN}[✓]${NC} $*"; }
warn()  { echo -e "${YELLOW}[!]${NC} $*"; }
error() { echo -e "${RED}[✗]${NC} $*" >&2; exit 1; }

echo ""
echo "═══════════════════════════════════════════"
echo "  Claude Code Token Monitor — 安装程序"
echo "═══════════════════════════════════════════"
echo ""

# ── 1. 检查依赖 ──────────────────────────────────────────────
command -v python3 >/dev/null 2>&1 || error "未找到 python3，请先安装 Python 3"
command -v bash    >/dev/null 2>&1 || error "未找到 bash"
info "依赖检查通过"

# ── 2. 创建目标目录 ───────────────────────────────────────────
mkdir -p "$HOOKS_DIR" "$TOKEN_DIR"
info "目录已就绪: $HOOKS_DIR"
info "目录已就绪: $TOKEN_DIR"

# ── 3. 复制脚本 ───────────────────────────────────────────────
install_script() {
    local src="$1" dst="$2"
    if [ -f "$dst" ] && cmp -s "$src" "$dst"; then
        warn "已是最新版本，跳过: $dst"
    else
        cp "$src" "$dst"
        chmod +x "$dst"
        info "已安装: $dst"
    fi
}

install_script "$SCRIPT_DIR/hooks/token-session.sh" "$HOOKS_DIR/token-session.sh"
install_script "$SCRIPT_DIR/hooks/token-monitor.sh" "$HOOKS_DIR/token-monitor.sh"
install_script "$SCRIPT_DIR/statusline/statusline.sh" "$TOKEN_DIR/statusline.sh"

# ── 4. 更新 settings.json ──────────────────────────────────────
if [ ! -f "$SETTINGS" ]; then
    warn "未找到 $SETTINGS，将创建最小配置"
    echo '{}' > "$SETTINGS"
fi

# 备份
BACKUP="${SETTINGS}.bak.$(date +%Y%m%d%H%M%S)"
cp "$SETTINGS" "$BACKUP"
info "已备份 settings.json → $BACKUP"

# Python 合并（仅用 stdlib）
python3 - "$SETTINGS" << 'PYEOF'
import json, sys

path = sys.argv[1]
with open(path, encoding='utf-8') as f:
    s = json.load(f)

changed = []

# ── SessionStart hook ─────────────────────────────────────────
SESSION_CMD = "bash ~/.claude/hooks/token-session.sh"
hooks_ss = s.setdefault("hooks", {}).setdefault("SessionStart", [])
if not hooks_ss:
    hooks_ss.append({"hooks": []})
ss_hooks = hooks_ss[0].setdefault("hooks", [])
if not any(SESSION_CMD in h.get("command", "") for h in ss_hooks):
    ss_hooks.insert(0, {
        "type": "command",
        "command": SESSION_CMD,
        "timeout": 5,
        "async": True
    })
    changed.append("SessionStart hook")

# ── Stop hook ────────────────────────────────────────────────
STOP_CMD = "bash ~/.claude/hooks/token-monitor.sh"
hooks_stop = s["hooks"].setdefault("Stop", [])
if not hooks_stop:
    hooks_stop.append({"hooks": []})
stop_hooks = hooks_stop[0].setdefault("hooks", [])
if not any(STOP_CMD in h.get("command", "") for h in stop_hooks):
    stop_hooks.append({
        "type": "command",
        "command": STOP_CMD,
        "timeout": 30,
        "statusMessage": "记录 token 统计..."
    })
    changed.append("Stop hook")

# ── statusLine ───────────────────────────────────────────────
STATUS_CMD = "bash ~/.claude/token-usage/statusline.sh"
if "statusLine" not in s:
    s["statusLine"] = {
        "type": "command",
        "command": STATUS_CMD,
        "refreshInterval": 10
    }
    changed.append("statusLine")
elif STATUS_CMD not in s["statusLine"].get("command", ""):
    print(f"[!] statusLine 已存在其他配置，未覆盖: {s['statusLine'].get('command')}")

# ── 写回 ─────────────────────────────────────────────────────
with open(path, 'w', encoding='utf-8') as f:
    json.dump(s, f, ensure_ascii=False, indent=2)
    f.write('\n')

if changed:
    for c in changed:
        print(f"[✓] 已写入: {c}")
else:
    print("[!] settings.json 无需变更（已是最新）")
PYEOF

echo ""
echo "═══════════════════════════════════════════"
echo "  安装完成！"
echo "  重启 Claude Code 会话即可看到效果："
echo "  • 状态栏显示实时 token 统计"
echo "  • 会话结束后弹出完整统计摘要"
echo "  • 数据保存于: ~/.claude/token-usage/YYYY-MM-DD/"
echo "═══════════════════════════════════════════"
echo ""
