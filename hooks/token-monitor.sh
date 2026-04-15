#!/usr/bin/env bash
set -uo pipefail
export LC_ALL=en_US.UTF-8

INPUT=$(cat)
SESSION_ID=$(echo "$INPUT" | jq -r '.session_id // empty' 2>/dev/null)
[ -z "$SESSION_ID" ] && exit 0

sleep 1  # 等待 JSONL 文件写入完成（前序 save-history.sh 已 sleep 3，此处保险等待）

SESSION_FILE=$(find "$HOME/.claude/projects" -name "${SESSION_ID}.jsonl" -type f 2>/dev/null | head -1)
if [ -z "$SESSION_FILE" ] || [ ! -f "$SESSION_FILE" ]; then
    exit 0
fi

python3 - "$SESSION_ID" "$SESSION_FILE" << 'PYEOF'
import fcntl, json, os, sys, tempfile
from datetime import datetime, timezone
from collections import Counter

session_id  = sys.argv[1]
session_file = sys.argv[2]
token_dir   = os.path.expanduser("~/.claude/token-usage")

# ── 工具提取 ─────────────────────────────────────────
def extract_tools(content):
    tools = []
    if not isinstance(content, list):
        return tools
    for block in content:
        if not isinstance(block, dict) or block.get('type') != 'tool_use':
            continue
        name = block.get('name', '')
        inp  = block.get('input', {})
        if name == 'Skill':
            tools.append({'type': 'Skill', 'skill': inp.get('skill', '')})
        elif name == 'Agent':
            agent_type = inp.get('subagent_type', '') or inp.get('model', '')
            tools.append({'type': 'Agent',
                          'agent_type': agent_type,
                          'description': inp.get('description', '')})
        elif name == 'Bash':
            tools.append({'type': 'Bash', 'command': inp.get('command', '')})
        elif name in ('Write', 'Edit', 'Read', 'Glob', 'Grep'):
            tools.append({'type': name, 'op': name,
                          'path': inp.get('file_path', inp.get('path', ''))})
        elif name.startswith('mcp__'):
            tools.append({'type': name, 'input': inp})
        elif name in ('WebFetch', 'WebSearch'):
            tools.append({'type': name,
                          'url': inp.get('url', ''),
                          'query': inp.get('query', '')})
        else:
            tools.append({'type': name, 'input': inp})
    return tools

# ── 文本提取 ─────────────────────────────────────────
def extract_text(content):
    if isinstance(content, str):
        return content
    if not isinstance(content, list):
        return ''
    parts = []
    for b in content:
        if not isinstance(b, dict):
            continue
        if b.get('type') == 'text':
            parts.append(b.get('text', ''))
        elif b.get('type') == 'tool_result':
            for sub in (b.get('content') or []):
                if isinstance(sub, dict) and sub.get('type') == 'text':
                    parts.append(sub.get('text', ''))
    return '\n'.join(p for p in parts if p)

# ── 解析会话 JSONL ────────────────────────────────────
def parse_session(filepath):
    rounds       = []
    pending_in   = None
    slug         = ''
    started_at   = None
    ended_at     = None
    model        = 'unknown'

    with open(filepath, encoding='utf-8') as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            try:
                entry = json.loads(line)
            except json.JSONDecodeError:
                continue

            if not slug and entry.get('slug'):
                slug = entry['slug']
            ts = entry.get('timestamp', '')
            if ts:
                if not started_at:
                    started_at = ts
                ended_at = ts

            msg  = entry.get('message', {})
            role = msg.get('role', '')

            if role == 'user':
                pending_in = {
                    'type': entry.get('type', 'user'),
                    'content_raw': msg.get('content', ''),
                    'content_text': extract_text(msg.get('content', '')),
                    'timestamp': ts
                }
            elif role == 'assistant':
                usage = msg.get('usage', {})
                if not usage:
                    continue
                if msg.get('model'):
                    model = msg['model']
                content    = msg.get('content', [])
                tools_used = extract_tools(content)
                rounds.append({
                    'round_index': len(rounds) + 1,
                    'timestamp':   ts,
                    'input':       pending_in or {},
                    'output': {
                        'model':       msg.get('model', model),
                        'content_raw': content,
                        'content_text': extract_text(content),
                        'tokens': {
                            'input':          usage.get('input_tokens', 0),
                            'output':         usage.get('output_tokens', 0),
                            'cache_creation': usage.get('cache_creation_input_tokens', 0),
                            'cache_read':     usage.get('cache_read_input_tokens', 0),
                        },
                        'tools_used': tools_used
                    }
                })
                pending_in = None

    return rounds, slug, model, started_at, ended_at

# ── 汇总工具调用 ──────────────────────────────────────
def build_tools_summary(rounds):
    skills, agents, commands, file_ops, mcp_calls, web_calls = [], [], [], [], [], []
    for r in rounds:
        for t in r.get('output', {}).get('tools_used', []):
            tp = t.get('type', '')
            if tp == 'Skill':
                s = t.get('skill', '')
                if s and s not in skills:
                    skills.append(s)
            elif tp == 'Agent':
                agents.append({'agent_type': t.get('agent_type', ''),
                                'description': t.get('description', '')})
            elif tp == 'Bash':
                commands.append(t.get('command', ''))
            elif tp in ('Write', 'Edit', 'Read', 'Glob', 'Grep'):
                file_ops.append({'op': tp, 'path': t.get('path', '')})
            elif tp.startswith('mcp__'):
                mcp_calls.append({'tool': tp, 'input': t.get('input', {})})
            elif tp in ('WebFetch', 'WebSearch'):
                web_calls.append({'tool': tp,
                                   'url': t.get('url', ''),
                                   'query': t.get('query', '')})
    return dict(skills=skills, agents=agents, commands=commands,
                file_ops=file_ops, mcp_calls=mcp_calls, web_calls=web_calls)

# ── 计算 totals ───────────────────────────────────────
def calc_totals(rounds):
    ti = to = tc = tr = 0
    for r in rounds:
        tk = r.get('output', {}).get('tokens', {})
        ti += tk.get('input', 0)
        to += tk.get('output', 0)
        tc += tk.get('cache_creation', 0)
        tr += tk.get('cache_read', 0)
    return {'input': ti, 'output': to,
            'cache_creation': tc, 'cache_read': tr,
            'actual': ti + to,           # 排除缓存的实际消耗
            'total':  ti + to + tc + tr, # 含缓存的全量 token
            'rounds': len(rounds)}

# ── 解析 subagents ────────────────────────────────────
session_dir   = os.path.dirname(session_file)
subagent_dir  = os.path.join(session_dir, session_id, 'subagents')
subagents     = []

if os.path.exists(subagent_dir):
    for fname in sorted(os.listdir(subagent_dir)):
        if not (fname.startswith('agent-') and fname.endswith('.jsonl')):
            continue
        agent_id   = fname[6:-6]
        agent_file = os.path.join(subagent_dir, fname)
        meta_file  = os.path.join(subagent_dir, f'agent-{agent_id}.meta.json')
        meta = {}
        if os.path.exists(meta_file):
            with open(meta_file, encoding='utf-8') as f:
                try: meta = json.load(f)
                except (json.JSONDecodeError, OSError): pass
        a_rounds, _, a_model, a_started, a_ended = parse_session(agent_file)
        a_totals = calc_totals(a_rounds)
        subagents.append({
            'agent_id':    agent_id,
            'agent_type':  meta.get('agentType', 'unknown'),
            'description': meta.get('description', ''),
            'totals':      a_totals,
            'tools_summary': build_tools_summary(a_rounds),
            'rounds':      a_rounds,
        })

# ── 解析主会话 ────────────────────────────────────────
rounds, slug, model, started_at, ended_at = parse_session(session_file)
totals        = calc_totals(rounds)
tools_summary = build_tools_summary(rounds)

# ── 构建完整记录 ──────────────────────────────────────
now = datetime.now(timezone.utc)
record = {
    'session_id':    session_id,
    'slug':          slug,
    'model':         model,
    'started_at':    started_at or now.isoformat(),
    'ended_at':      ended_at   or now.isoformat(),
    'totals':        totals,
    'tools_summary': tools_summary,
    'rounds':        rounds,
    'subagents':     subagents,
}

# ── 写入日志 ──────────────────────────────────────────
today     = now.strftime('%Y-%m-%d')
day_dir   = os.path.join(token_dir, today)
sess_dir  = os.path.join(day_dir, 'sessions')
os.makedirs(sess_dir, exist_ok=True)

# sessions/[uuid].json —— 完整记录（原子写入，防止并发读到半写文件）
sess_file = os.path.join(sess_dir, f'{session_id}.json')
tmp_file = sess_file + '.tmp'
with open(tmp_file, 'w', encoding='utf-8') as f:
    json.dump(record, f, ensure_ascii=False, indent=2)
os.replace(tmp_file, sess_file)

# total.json —— 轻量摘要数组（无 rounds 消息内容）
summary = {k: v for k, v in record.items() if k != 'rounds'}
summary['subagents'] = [
    {k: v for k, v in s.items() if k != 'rounds'}
    for s in subagents
]
total_file = os.path.join(day_dir, 'total.json')
tmp_total = total_file + '.tmp'
with open(total_file, 'a+', encoding='utf-8') as f:
    fcntl.flock(f, fcntl.LOCK_EX)
    try:
        f.seek(0)
        content = f.read().strip()
        arr = json.loads(content) if content else []
        arr.append(summary)
        with open(tmp_total, 'w', encoding='utf-8') as tf:
            json.dump(arr, tf, ensure_ascii=False, indent=2)
        os.replace(tmp_total, total_file)
    finally:
        fcntl.flock(f, fcntl.LOCK_UN)

# ── 构建 systemMessage ────────────────────────────────
def fmt(n):
    return f"{n:,}"

lines = [
    f"📊 会话结束 | {model} | {totals['rounds']}轮交互",
    f"实际消耗 {fmt(totals['actual'])}  总计 {fmt(totals['total'])}",
    f"输入 {fmt(totals['input'])}  输出 {fmt(totals['output'])}  "
    f"缓存命中 {fmt(totals['cache_read'])}  创建 {fmt(totals['cache_creation'])}"
]

if subagents:
    lines.append("")
    for s in subagents:
        st = s.get('totals', {})
        desc = s.get('description', '')[:50]
        lines.append(f"  └─ [{s.get('agent_type', '?')}] {desc}")
        lines.append(f"     实际 {fmt(st.get('actual',0))}  输入 {fmt(st.get('input',0))}  输出 {fmt(st.get('output',0))}")

tool_parts = []
ts = tools_summary
if ts.get('skills'):
    tool_parts.append(f"🛠 技巧: {', '.join(ts['skills'])}")
if ts.get('agents'):
    cnt = Counter(a['agent_type'] for a in ts['agents'])
    tool_parts.append("🤖 Agent: " + ', '.join(f"{t}×{c}" for t,c in cnt.items()))
if ts.get('commands'):
    cmds = ts['commands']
    preview = ', '.join(c.split()[0] for c in cmds[:3] if c)
    suffix = f"...（共{len(cmds)}条）" if len(cmds) > 3 else ""
    tool_parts.append(f"⌨️ 命令: {preview}{suffix}")
if ts.get('file_ops'):
    cnt = Counter(f['op'] for f in ts['file_ops'])
    tool_parts.append("📄 文件: " + ', '.join(f"{op}×{c}" for op,c in cnt.items()))
if ts.get('mcp_calls'):
    tool_parts.append(f"🔌 MCP: {len(ts['mcp_calls'])}次")
if ts.get('web_calls'):
    tool_parts.append(f"🌐 Web: {len(ts['web_calls'])}次")

if tool_parts:
    lines.append("")
    lines.extend(tool_parts)

print(json.dumps({"systemMessage": "\n".join(lines)}, ensure_ascii=False))
PYEOF

exit 0
