# implementation-notes · tmux-claude-coord 批次 1（2026-11-09）

范围：报告项 1-4 + bash 5.2 `&` 渲染修复。

## Deviations

1. **接班旧窗口只保留、不改名**（原报告提过 rename）。保留原名可减少对正在排查现场的干扰；窗口清理由用户点名。
2. **coord.md 的本地改写不自动合并进新模板**。`upgrade.sh --apply` 只写 `coord.md.new`；`succeed.sh` 握手成功后替换并备份旧文件为 `coord.md.gen<N>.prev`。私有条款应迁到 `coord.local.md`（永不覆盖）。自动三方合并合同文本风险大于收益。
3. **`init.sh` 也支持 `--timeout`**（默认 90），不只 spawn；新建 coord 与 worker 共用同一等待逻辑。
4. **新增 UTF-8 locale 前置检查**：bash 3.2 的 `printf %q` 在 C locale 会把中文转义成字节串，曾使 coord.md 命令从约 6KB 膨胀到约 20KB，超过 tmux 约 16KB 命令上限。非 UTF-8 直接拒绝并提示，不静默发坏命令。
5. **复用不再要求 handoff 为 ready**：只看窗口存活 + `exec claude` + cwd + workspace.md 身份；handoff 状态打印为参考。死窗格检查移到 cwd 之前（死窗格可能读不到 cwd）。
6. **`--recheck` 接受任意非 none 的 AIW_READY、非 booting 状态**：补验时拿不到上次 nonce，且 worker 可能已从 working 进入 ready/waiting；仍核对该 worker 自己的窗口与 handoff。
7. **新增 `scripts/lib.sh` 与 `tests/run.sh`**：消除四个脚本的渲染/tmux/握手重复逻辑；测试用私有 socket + 假 claude，失败用例保留沙盒现场。
8. 仓库基线先补同步了已安装副本独有的「信任链」条款（提交 `58f5d2d`），否则新渲染会丢条款。

## 验证记录

- 旧版快照 `/tmp/aiw-old-skill`：7 通过 / 13 失败（复现 &、前缀误匹配、复用误判、无 --timeout/--recheck、无 succeed/upgrade、死窗格提示顺序）。
- 新版：37 通过 / 0 失败，bash 5.2.37 与 /bin/bash 3.2.57 各跑一遍。
- 真实 `.aiw` 的 /tmp 副本 upgrade diff-only：g4a worker.md 恰好补 8 行无人值守；afm/rejev worker.md 无差异；coord.md 差异只落 `.new` 语义，不改原文件。

## 2026-11-22 状态与启动地基

### Deviations

1. **短启动采用 prompt / BOOT 文件 + `$(cat ...)`，没有新增独立 launcher 可执行文件。**三个入口共用 `aiw_prepare_launch`，启动参数不再携带长中文正文，同时保留 `exec ... claude` 身份可核验。
2. **代际 fencing 使用进程环境身份，不是防伪安全令牌。**新 coord 带 `AIW_ROLE=coord` 与启动代际，worker 明确不继承 coord 代际；旧代与 worker 调用协调入口会被拒绝。无 `AIW_*` 的入口会话仍可直接运维，旧版已运行 coord 也不会被追溯补齐环境身份。
3. **接班改为两阶段激活。**新 coord 先写 ready / generation / attempt 并停下；`workspace.md` 指针切换后，由旧 coord 或入口会话通知它核对身份并恢复下一步。这样避免新 coord 在尚未成为当前 coord 时执行共享写入，但多了一次必要的跨会话通知。
4. **旧 handoff 不自动改写。**唯一旧式「下一步」继续兼容并提示迁移；多个历史标题、重复或损坏的机读标记对一律拒绝，由人先标出唯一当前步骤，不靠标题位置猜测。
5. **worker 的 `task_id` 默认等于安全短名，`attempt_id` 是本次 nonce。**本批只建立关联字段与进程身份，不引入跨任务调度队列。

### 验证记录

- 新回归先对旧实现运行：43 通过 / 11 失败，复现长启动命令、永久禁派边界、旧代派工及多段「下一步」误接班。
- 新实现完整回归：11 组、71 项断言，bash 5.2.37 与 /bin/bash 3.2.57 各跑一遍。
- 真实 Claude 的 init → spawn → succeed → 改报 E2E 仍未完成；既有尝试止于信任弹窗和权限拒绝，没有把替身结果记成真实通过。

## 2026-11-22 批次二：对账、锁与迁移

### Deviations

1. **`doctor.sh` 只做一次性只读对账，不自动回写 board。**自由格式的中文看板状态不适合让脚本猜测语义；它输出 FINDING / CLEANUP_CANDIDATE / STALE_LOCK_CANDIDATE，由 coord 或用户决定后续动作。没有新增守护进程。
2. **重资源锁不提供等待或排队。**`acquire` 忙即退出并显示 owner；等待策略属于后续意外矩阵。`release` 对空闲锁幂等，对身份不符、owner 缺失、锁目录有额外文件均拒绝，陈旧锁不自动清理。
3. **全机锁先核 session 再判断 worker 是否存活。**否则另一个项目恰好使用同名 worker 时会被误报为陈旧锁。
4. **handoff 迁移独立成 `migrate.sh`，默认预览，整批预检后才应用。**不混入 `upgrade.sh` 的合同更新；历史 worker 的原始代际不可考时写 `unknown`，不伪造。

### 验证记录

- 新入口尚未实现时：71 通过 / 3 失败，三个新增用例分别停在 heavy / doctor / migrate。
- 当前完整回归：14 组、105 项断言；新增检查覆盖锁占用与身份释放、跨项目锁防误判、doctor 零改写、清理候选及迁移备份/整批拒绝。

## 2026-11-22 批次三：策略与运行恢复层

### Deviations

1. **watchdog / backoff / ready queue 独立为 `coord-ops`，不进入核心 init。**核心只新增 `policy.md` 和意外矩阵；ops 默认一次性运行，`--watch` 也是显式前台循环，不安装调度器。
2. **429 不采用通用命令包装重试。**`backoff.sh` 只更新同 attempt 的 handoff 与事件账，避免把可重试的读取和不可重试的副作用混为一谈。模型 fallback 只输出策略建议，不自动切换。
3. **watchdog 只报告 recovery / stale candidate。**不自动重启、派工、释放锁或发跨会话消息；真实恢复仍需当前 coord 按策略和权限执行。
4. **ready queue 不实现自动调度。**`next` 只选当前代 ready 项，真实 spawn 握手后才能 `ack`。换班后旧代队列项不自动继承，新 coord 必须复核决策再重新提交。

### 验证记录

- 核心：15 组、113 项断言；新增 policy 生成、重跑不覆盖、upgrade 缺失才创建，以及 coord/worker 读取策略。
- coord-ops：21 项断言，bash 5.2.37 与 /bin/bash 3.2.57 各跑一遍；覆盖旧 attempt 拒绝、退避候选、入队幂等、优先级选择与 ready 握手 ack。
- 真实 429 和 watchdog 跨会话恢复未做 E2E，不把候选生成记为恢复成功。

## 2026-11-22 批次四：跨项目经营层

### Deviations

1. **跨项目状态独立为 `coord-meta`，不写进任一项目 coord。**用户级 meta home 保存项目注册、递增决策版本和证据账；全局 next 只选择，不替代项目内派工。
2. **效果数据只接受显式记录与证据文件。**不自动采集或估算 token、费用、交付量；evidence 带 SHA-256，event ID 幂等。日报的「—」表示未记录，不表示实际为零。
3. **日报默认 stdout，输出文件拒绝覆盖。**doctor 异常按项目记入报告，不阻断其他项目，也不触发自动清理。
4. **webhook 绑定报告实际 SHA-256。**没有配置或 SHA 不符就不发送；coord 不得自行调用。测试使用假 curl，未向外部端点发送任何内容。

### 验证记录

- coord-meta：21 项断言，bash 5.2.37 与 /bin/bash 3.2.57 各跑一遍；覆盖全局优先级切换、决策重放、证据账冲突、日报与 webhook SHA 门。
- 真实 webhook 未测；全局队列与日报只完成隔离脚本验证。
