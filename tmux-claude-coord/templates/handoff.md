AIW_STATUS: booting
AIW_READY: none
AIW_COORD_GENERATION: {{COORD_GEN}}
AIW_TASK_ID: {{TASK_ID}}
AIW_ATTEMPT_ID: {{ATTEMPT_ID}}

# Handoff：{{WORKER}}

- Brief：{{BRIEF}}
- 当前任务：等待开场指令
- 当前阶段：启动中
- 持有资源：无

## 已完成

无。

## 验证证据

无。未执行的检查不得写成通过。

## 下一步

AIW_NEXT_BEGIN
读取工作合同与 brief，完成本次 ready 握手。
AIW_NEXT_END

## 阻塞 / 待协调

无。
