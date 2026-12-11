# XTools 在线升级与公开分发真机验收记录

- **计划工作项**：UP-01 ~ UP-12
- **自动化回归命令**：`bash App/Tests/OnlineUpdate/run.sh all`

## 外部依赖与真实环境待确认项

| 序号 | 矩阵项 / 验收目标 | 本机自动化状态 | 待真实环境确认项 | 状态 |
| --- | --- | --- | --- | --- |
| 1 | 渠道配置、Bundle ID 动态化、Sparkle 锁校验、空闲保护、appcast/SSH 原子发布 | 已通过离线/隔离自动化套件 | — | 自动化已通过 |
| 2 | Developer ID Application 签名 + Apple 公证 + Hardened Runtime 冒烟 | 脚本与校验逻辑已验证 | 本机当前无 Developer ID 证书与公证 profile | 待正式证书签收 |
| 3 | Universal 2（arm64 + x86_64）与 Intel Mac 实机启动 | 校验脚本已就绪 | 本机为 arm64 且无 rustup x86_64 target | 待双架构环境签收 |
| 4 | `ubuntu@dockerun.com` 生产 OpenResty 443 路由与外网 A→B→C 两次联网升级 | 本地隔离发布夹具已通过 | 需生产服务器写授权与实网演练 | 待生产发布签收 |
