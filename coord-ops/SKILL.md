---
name: coord-ops
description: >-
  tmux-claude-coord 的可选运行层：429 退避记录、外部只读 watchdog、带决策与 attempt 关联的 ready queue。
  用户提到主管 429/配额恢复、停滞检测、worker 无进展、外部巡检或待派队列时使用；不自动换模型、重启或派工。
argument-hint: '--project /absolute/path/to/project [--once]'
disable-model-invocation: true
user-invocable: true
metadata:
  author: qrq
  title: Coord 运行恢复
  version: 0.1.0
  license: MIT
---

# coord-ops · 核心之外的运行恢复层

先使用 `tmux-claude-coord` 建立工作区。本技能只补三类确定性动作：记录 429 退避、从 coord 外部发现恢复候选、维护可选 ready queue。它不是自动运维平台。

## 硬边界

- 不自动执行任意命令重试，不自动重启会话、换模型、kill 窗口、释放锁或清理资源。
- 默认 `--once`；`--watch` 是用户显式启动的前台循环，不安装 cron、launchd 或守护进程。
- watchdog 的候选写入 `.aiw/ops/watchdog.log`；关键当前状态仍在 handoff，历史事件不反向覆盖当前状态。
- 模型回退只读 `policy.md` 并输出建议；`fallback_model: none` 表示没有预授权。
- 跨会话消息、harness 权限与用户当次授权仍是独立门槛。

## 429 退避

```bash
bash "$HOME/.claude/skills/coord-ops/scripts/backoff.sh" \
  --project "/absolute/path/to/project" --worker "issue-123" --attempt "<当前 attempt>"
```

只接受 429。脚本核对 handoff 的 attempt，写入 blocked、retry count、原因和 `AIW_WAKE_AT`，并追加 `.aiw/ops/events.tsv`。超过 `retry_429_max` 后不再给重试候选。`--delay-seconds` 用于明确覆盖退避时长。

## 外部 watchdog

```bash
bash "$HOME/.claude/skills/coord-ops/scripts/watchdog.sh" --project "/absolute/path/to/project" --once
bash "$HOME/.claude/skills/coord-ops/scripts/watchdog.sh" --project "/absolute/path/to/project" --watch --interval 60
```

每次先调用核心 `doctor.sh`，再检查到期退避和存活 working worker 的 handoff 停滞。退出 0 无发现，非 0 表示有候选或对账异常。恢复候选不等于恢复执行；交给入口会话或当前 coord 按 policy 和权限处理。

## 可选 ready queue

```bash
bash "$HOME/.claude/skills/coord-ops/scripts/queue.sh" submit \
  --project "/absolute/path/to/project" --task "issue-123" \
  --brief "/absolute/path/to/project/.aiw/briefs/issue-123.md" \
  --decision "user-20261122-01" --priority 50
bash "$HOME/.claude/skills/coord-ops/scripts/queue.sh" next --project "/absolute/path/to/project"
# 当前 coord 自行按核心 spawn.sh 启动；ready 握手成功后：
bash "$HOME/.claude/skills/coord-ops/scripts/queue.sh" ack \
  --project "/absolute/path/to/project" --task "issue-123" --attempt "<真实 attempt>"
```

同 task + 同 decision / 内容重复提交幂等；内容冲突不覆盖。`next` 只读选择当前代最高优先级项，同优先级按 task 名稳定排序。换班后旧代 ready 项不会被新代选中；新 coord 必须复核其 brief 与用户决策，再以新代际重新提交，不能静默继承执行授权。`ack` 必须匹配真实 handoff 的 attempt 与 ready 标记，成功后将 ready 改为 spawned；没有自动 spawn 命令。

## 验证

`tests/run.sh` 使用临时目录和真实脚本，不测语言模型质量。真实 429、外部通知和跨会话恢复仍须单独 E2E；不得把 recovery candidate 记成恢复成功。
