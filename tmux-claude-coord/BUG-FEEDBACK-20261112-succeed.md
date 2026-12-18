# BUG FEEDBACK · succeed.sh（2026-11-12 实证，来自 alpha-lab/afm 工作区）

> 供技能维护侧下次更新消费。入口会话（用户已授权「你来判断」沉淀）。
> 影响版本：2026-11-09 批次 1（SKILL.md 20:36 / implementation-notes.md 同日）。

## Bug 1 · awk 取首个「## 下一步」节 → 注入过时指令（咬两代）

- **现象**：连续两代接班（coord2、coord3，均 2026-11-10/12）的开场提示被注入
  **11-02 初代 coord 的过时「下一步」**（A 恢复演练/C 立新 case/#323-B——早已落地）。
  幸靠开场提示「完成后只回复」纪律，两代都未实际执行；但第二代还带着
  `--model opencode-go/deepseek-v4.1-flash[1m]`（该档 429 爆配额），若执行即死。
- **根因**（coord3 定位）：`succeed.sh` 用 `awk '/^## 下一步/'` 类逻辑取 handoff 中
  **第一个**同名章节；交接页历史上被多代追加，存在多个「## 下一步」节，取到最旧的。
- **建议修法**：取**最后一个**「## 下一步」（`tac`+`awk` 或记录行号取 max）；
  或换代时由 succeed.sh 自动把旧节改名为「## 下一步（历史·YYYY-MM-DD）」再取当前节。

## Bug 2 · sed 报错 + 代数 fallback 撞历史名（2026-11-10 实证）

- **现象**：`succeed.sh` 更新 workspace.md 时报
  `sed: 1: "- coord 代数：2\n": invalid command code -`（macOS BSD sed）。
  代数解析失败后 fallback 默认 2——撞上 11-02 已存在的 `coord2` 窗口名/handoff 文件名
  （`handoffs/coord2.md` 是历史文件，握手标记写进了错误的旧文件 `coord.md`/`coord2.md`）。
- **建议修法**：① sed 表达式改 POSIX 兼容写法（`-e` 显式分隔或 awk 替代）；
  ② fallback 命名前先探测 `handoffs/<name>.md` 是否已存在，存在则递增到未用名；
  ③ 接班命名序列建议查 workspace.md 代数 + 现存 handoff 文件名取 max+1，不依赖单一来源。

## Bug 3 · 90 秒握手假阴性（低危，两代实证）

- 现象：两代接班均在 90 秒内实际完成握手（pane 活跃、nonce 回写），但脚本报
  「未在 90 秒内完成 ready 握手；workspace.md 指针未改」，指针要人工补。
- 建议：超时后自动做一次 `--recheck` 补验（spawn.sh 已有该机制，succeed.sh 复用）。

## 实证记录

- coord2（2026-11-10 19:01 起）：Bug 1+2+3 全中；人工纠偏后正常运行。
- coord3（2026-11-12 起）：Bug 1+3；人工纠偏后正常运行至今（wave3 已交付合并）。
- 绕坑操作（入口会话现行）：每次 succeed 换代后**必发一条纠偏消息**
  （声明真下一步来源 + 禁用指定坏档），并人工补 workspace.md 指针。
