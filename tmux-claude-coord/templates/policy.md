# 项目协调策略

AIW_POLICY_SCHEMA: 1
max_active_workers: 2
retry_429_max: 2
retry_429_base_seconds: 900
fallback_model: none

本文件保存用户确认的偏好与授权边界，`init.sh` 重跑和 `upgrade.sh` 不覆盖。修改时同时记录日期、用户原话与适用范围；`none` 表示没有预授权，不代表让 AI 自行选择。

## 偏好与授权

- 默认最多两个活跃 worker；只有本文件或当次用户指令明确给出模型时，才可使用对应 `--model`。
- `fallback_model: none` 时，429 / 配额错误只退避和上报，不换模型。非 none 也必须核对它是否明确适用于当前项目、任务和本次错误。
- push、merge、deploy、publish、删远端资源及对外发消息不做长期预授权；每次仍按合同和 harness 权限执行。
- 本策略不降低权限，不接受信任弹窗，不启用危险模式，也不能解除 auto mode 拦截。

## 意外矩阵：如果 X，那么 Y

| 如果 | 那么 |
|---|---|
| 429 / 配额 / 速率限制 | 停止当前请求重试；在 handoff 记录 `blocked`、错误类别、attempt 和下次可检查时间。可使用 coord-ops 的 backoff 记录；到期只生成恢复候选。只有策略明确覆盖时才建议回退模型，仍需核对 harness 权限。 |
| 权限拒绝 / auto mode 拦截 | 保留现场并写 `pending.md`；不更换会话、命令形态、消息拆分或 TTY 粘贴绕过。由用户在执行会话直接确认或调整权限后再试。 |
| CI pending | 记录 commit SHA 与检查上下文；等待通知或明确检查时间，不做紧密轮询。CI 绿不等于已获 merge / push 授权。 |
| worker 无进展 / idle 但无更新 | 做一次 `capture-pane` + `doctor.sh`；区分弹窗、死窗格、消息未消化。保留 worker 与 handoff，用 `--recheck` 补验，不重复 spawn。 |
| coord 或 worker 上下文过重 | 先更新 board / handoff / pending 与资源状态，再按代际协议换班；不靠新会话印象续跑。 |
| SendMessage 不可用或仅送达未读 | 把消息写为 `.aiw/inbox/` 独立文件并给出路径；关键状态仍写 handoff，不把沉默当同意。 |
| 完成判据缺证据 | 状态保持 working 或 blocked；没有运行的检查不得写成通过，worker 自报完成不等于 coord 验收。 |
