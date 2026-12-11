# XTools 配置导出与迁移预览真机验收记录

- **计划工作项**：CF-01 ~ CF-05
- **自动化回归命令**：`bash App/Tests/ConfigurationMigration/run.sh all`

## 人工真机验收清单（Live Checklist）

| 序号 | 场景 | 预期结果 | 实测环境 | 状态 |
| --- | --- | --- | --- | --- |
| 1 | 导出 `.xtools-config.json` 并检查内容 | 不含绝对路径、屏幕 UUID、系统授权或剪贴板数据，包含 `.stageForShelf` 等 Finder 配置 | 待真机填写 | 待人工签收 |
| 2 | 跨机（或隔离偏好域）选择性导入预览 | 明确展示 5 个包含模块与不包含项，热键冲突显示占用状态，预览零持久化 | 待真机填写 | 待人工签收 |
| 3 | 提交失败与崩溃重启恢复 | 注入失败后全部模块回滚（含原缺失键），重启自动清理/恢复 `configuration-migration-pending-v1.json` | 已通过自动化夹具 | 待双机复核 |
