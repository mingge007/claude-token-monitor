# claude-token-monitor

Claude Code 的 token 消耗监控集成，通过 Hook 机制零侵入地统计每次会话的 token 用量。

## 功能

- **状态栏实时显示**：每 10 秒刷新，显示当前会话的输入/输出/缓存 token
  ```
  实0.3k ↑0.4k ↓262.3k 缓存读27.6m写0.9m
  ```
- **会话结束摘要**：会话关闭时弹出完整统计，包含轮次、工具调用、subagent 详情
  ```
  📊 会话结束 | claude-sonnet-4-6 | 190轮交互
  实际消耗 210,341  总计 20,135,787
  输入 303  输出 210,038  缓存读 19,143,433  写 781,937

  🛠 技巧: superpowers:brainstorming, vv-workflow-tdd
  🤖 Agent: Explore×3, Plan×1
  📄 文件: Read×42, Edit×18, Write×5
  ```
- **持久化日志**：按日期分目录保存，支持离线分析
  ```
  ~/.claude/token-usage/
  └── 2024-01-15/
      ├── total.json          # 当日所有会话摘要
      └── sessions/
          └── {uuid}.json     # 每个会话完整记录（含每轮交互详情）
  ```

## 依赖

| 依赖 | 必需 | 说明 |
|------|------|------|
| `bash` | ✅ | macOS/Linux 自带 |
| `python3` | ✅ | 仅用标准库，无需额外安装包 |
| [claude-hud](https://github.com/jarrodwatts/claude-hud) | 可选 | 状态栏有 HUD 时自动拼接；无 HUD 时单独显示 token |

## 安装

```bash
git clone https://github.com/your-username/claude-token-monitor.git
cd claude-token-monitor
bash install.sh
```

重启 Claude Code 会话后立即生效。

## 卸载

```bash
bash uninstall.sh
```

历史数据目录 `~/.claude/token-usage/` 不会自动删除。

## 手动安装

如果不想运行脚本，参考 `settings-snippet.json` 手动将三处配置合并到 `~/.claude/settings.json`：

1. **SessionStart hook** — 会话开始时记录 session_id
2. **Stop hook** — 会话结束时解析 JSONL 并统计
3. **statusLine** — 状态栏实时刷新

然后将脚本复制到对应位置：
```bash
cp hooks/token-session.sh  ~/.claude/hooks/
cp hooks/token-monitor.sh  ~/.claude/hooks/
cp statusline/statusline.sh ~/.claude/token-usage/
chmod +x ~/.claude/hooks/token-session.sh \
         ~/.claude/hooks/token-monitor.sh \
         ~/.claude/token-usage/statusline.sh
```

## 数据格式

每个会话 JSON 记录：
```json
{
  "session_id": "...",
  "model": "claude-sonnet-4-6",
  "started_at": "2024-01-15T10:00:00Z",
  "ended_at": "2024-01-15T11:30:00Z",
  "totals": {
    "input": 303,
    "output": 210038,
    "cache_creation": 781937,
    "cache_read": 19143433,
    "actual": 210341,
    "total": 20135712,
    "rounds": 190
  },
  "tools_summary": {
    "skills": ["superpowers:brainstorming"],
    "agents": [{"agent_type": "Explore", "description": "..."}],
    "commands": ["mvn test", "git status"],
    "file_ops": [{"op": "Edit", "path": "src/..."}],
    "mcp_calls": [],
    "web_calls": []
  },
  "subagents": [...]
}
```

## 工作原理

```
Claude Code 会话开始
  └─ SessionStart hook → token-session.sh
       └─ 写入 ~/.claude/token-usage/current.json（保存 session_id）

状态栏（每 10s 刷新）
  └─ statusline.sh
       └─ 读取当前会话 JSONL，实时累加 token

会话结束
  └─ Stop hook → token-monitor.sh
       └─ Python 解析主会话 + 所有 subagent JSONL
            ├─ 写入 sessions/{uuid}.json（完整记录）
            ├─ 追加 total.json（日汇总）
            └─ 输出 systemMessage（弹出统计摘要）
```

## License

MIT
