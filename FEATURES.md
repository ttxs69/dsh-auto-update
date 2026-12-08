# FEATURES

功能清单：每条写明它做什么、在哪实现、怎么验证。状态：可用 · 实验性 · 进行中 · 计划。

| 功能 | 状态 | 实现 | 验证 |
| --- | --- | --- | --- |
| 每小时检查通道版本，有更新就装并重启 dsh web | 可用 | `dsh-update.sh` `cmd_run`、`update_to`；`launchd/dsh-update.plist.template` `StartInterval` | `drill.sh` 阶段 3 |
| 空闲守卫：会话树 N 分钟内有写入就不更新 | 可用 | `dsh-update.sh` `idle_ok`、`defer` | `drill.sh` 阶段 2 |
| 健康检查：HTTP 墙返回 401 或 200，且端口属于一个不是重启前的 dsh 进程 | 可用 | `dsh-update.sh` `health_ok`、`service_restart`（记 `OLD_PID`） | `drill.sh` 阶段 3、4 |
| 回滚并钉住坏版本 | 可用 | `dsh-update.sh` `update_to`、`state_put skip=` | `drill.sh` 阶段 4、5 |
| npm 失败且没动目录：不重启、不钉版本 | 可用 | `dsh-update.sh` `update_to`（比对 `tree_stamp`） | `drill.sh` 阶段 6 |
| 中断恢复：补做 pending 重启，用 last_good 修复坏目录 | 可用 | `dsh-update.sh` `cmd_run` | `drill.sh` 阶段 7、8 |
| 不降级：只装严格更新的 semver | 可用 | `dsh-update.sh` `is_newer` | `drill.sh` 阶段 1（10 组用例） |
| 服务已停、未加载、registry 不可读、并发锁 | 可用 | `dsh-update.sh` `cmd_run`、`lock_take` | `drill.sh` 阶段 9 到 12 |
| 推迟超过阈值后发一次 macOS 通知 | 可用 | `dsh-update.sh` `defer`、`notify` | 人工（`osascript`，best effort） |
| 一键安装：渲染 plist、装脚本、加载 job | 可用 | `install.sh` | `--dry-run` 加 `plutil -lint`；本机实装 |
| 端到端验证：真 npm 安装、真 launchd、真 dsh web | 可用 | `drill.sh`、`drill/health-seam.sh`、`drill/npm-fake.sh` | 2026-12-07 全绿（macOS 26.5.1 arm64） |
| 与现有方案的差异 | 可用 | `README.md`「现有方案」 | 2026-12-08 调研，见 EVENTS |
| 装完校验整棵树：版本、前端入口和它引用的本地资源 | 计划 | — | — |
| 暂存安装再换目录，替代原地 `npm i -g` | 计划 | — | — |
| 回滚用本地快照，不依赖 registry | 计划 | — | — |
| 连续失败熔断 | 计划 | — | — |
| 宿主起不来时先安全模式隔离插件 | 计划 | — | — |
| Linux / systemd timer | 计划 | — | — |
| 精确判断有没有 turn 在跑，替代 mtime | 计划 | — | — |
