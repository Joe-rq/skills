# 双谱系评审配置 · {{SESSION}}（.aiw/review.md · onboard --dev 生成）

各项目自填本机可用的评审 harness 与调用模板；模板过期或报错时更新此文件，不改技能合同。

## 谱系 A

- harness：<待填，如 codex exec / opencode run / 其它能吃 stdin 的只读评审命令>
- 调用模板：<待填，含模型参数；先把输入落成文件再经 stdin 喂入，禁止插值进 shell>

## 谱系 B（须与 A 不同厂商谱系）

- harness：<待填>
- 调用模板：<待填>

## 降级顺序

- A 不可用（429、封号、auth 失败、代理故障）时走 B 加备用谱系 C，仍凑齐两个不同谱系，不降级为单评审。
- 路径一律用绝对路径；评审输出落 `.aiw/evidence/<TAG>/`，收敛标准为无 P0/P1/P2。

## 已知参数坑

- <版本相关的 harness 参数变化记在这里，例如 codex exec 已移除 -a/--ask-for-approval。>
