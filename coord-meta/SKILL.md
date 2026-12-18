---
name: coord-meta
description: >-
  tmux-claude-coord 的可选跨项目经营层：项目注册、全局优先级、版本化决策、证据化交付/介入/恢复/成本账、日报和显式 webhook。
  用户提到跨项目排序、经营日报、自主系统效果指标或决策版本时使用；不把在线时长当交付。
argument-hint: 'register | priority | next | record | report | webhook'
disable-model-invocation: true
user-invocable: true
metadata:
  author: qrq
  title: Coord 跨项目经营
  version: 0.1.0
  license: MIT
---

# coord-meta · 多项目经营，不替代项目 coord

项目内状态仍由 `tmux-claude-coord` 管理，恢复候选由 `coord-ops` 管理。本技能只维护用户级 `$HOME/.claude/aiw/meta/`：项目注册表、决策日志、证据账与日报。它不会读取或修改全局 Claude 权限。

## 登记与全局优先级

```bash
bash "$HOME/.claude/skills/coord-meta/scripts/registry.sh" register \
  --project "/absolute/path/to/project" --priority 50
bash "$HOME/.claude/skills/coord-meta/scripts/registry.sh" priority \
  --project "/absolute/path/to/project" --priority 80 \
  --decision "user-20261122-priority-01" --reason "用户原话或可核查理由"
bash "$HOME/.claude/skills/coord-meta/scripts/registry.sh" list
bash "$HOME/.claude/skills/coord-meta/scripts/registry.sh" next
```

优先级变化写入递增版本和唯一 decision ID，再更新当前注册表；同 decision 重放幂等，旧版本不能覆盖后续决定。`next` 按全局优先级调用各项目 `coord-ops` ready queue，只选择，不自动 spawn。

## 证据账：效果而不是在线时长

```bash
bash "$HOME/.claude/skills/coord-meta/scripts/record.sh" \
  --project "/absolute/path/to/project" --task "issue-123" --attempt "<attempt>" \
  --event "delivery-issue-123-01" --metric delivery --value 1 \
  --evidence "/absolute/path/to/acceptance.md"
```

支持 `delivery`、`intervention`、`recovery_seconds`、`input_tokens`、`output_tokens`、`cost_usd`、`cost_cny`。只记录实际测量值，不估算 token 或费用。evidence 必须存在，账本同时记录其 SHA-256；event ID 重放幂等，内容冲突拒绝。没有证据的空档应在日报显示「—」，不能补零。

## 经营日报

```bash
bash "$HOME/.claude/skills/coord-meta/scripts/report.sh" --date 2026-11-22
bash "$HOME/.claude/skills/coord-meta/scripts/report.sh" --date 2026-11-22 --output "/new/path/coord-2026-11-22.md"
```

日报按全局优先级排列项目，汇总当前 coord 代际、doctor 结果、ready 数量和当日证据账。doctor 非零会写进报告，不阻断其他项目汇总。输出文件已存在时拒绝覆盖。

## 可选 webhook

默认没有 webhook，也不会发送。需要时由用户创建 `$HOME/.claude/aiw/meta/webhook.conf`：

```text
AIW_WEBHOOK_URL: https://user-approved-endpoint
```

然后针对一份已经审阅的报告，显式运行：

```bash
bash "$HOME/.claude/skills/coord-meta/scripts/webhook.sh" \
  --report "/absolute/path/to/report.md" --confirm-sha "<报告实际 SHA-256>"
```

URL 只接受 HTTPS。SHA 不符不发送；请求内容就是该报告原文，不夹带其他文件。该命令是对外发送动作，不能由 coord 自行替用户发起。成功只表示远端 HTTP 接受，不代表业务已读或同意。

## 验证边界

`tests/run.sh` 使用临时 meta home 和假 curl，不访问真实项目注册表或网络。测试验证优先级版本、全局选择、证据账幂等、日报与 webhook SHA 门；真实 webhook 端点仍需用户另行验收。
