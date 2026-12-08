# FEATURES

功能清单：每条写明它做什么、在哪实现、怎么验证。状态：可用 · 实验性 · 进行中 · 计划 · 不做。

| 功能 | 状态 | 实现 | 验证 |
| --- | --- | --- | --- |
| 每小时检查 `latest`，有更新就装并重启 dsh web | 可用 | `dsh-update.sh` `run`、`restart`；plist `StartInterval` | `drill.sh` 阶段 7 |
| 不降级：只装严格更新的 semver | 可用 | `newer` | `drill.sh` 阶段 1 |
| 空闲检查：会话树 120 分钟内有写入就不动 | 可用 | `run`（`find -mmin`），`--force` 跳过 | `drill.sh` 阶段 2 |
| npm 残留目录拒绝安装 | 可用 | `run`（`ls -d .dsh-*`） | `drill.sh` 阶段 5 |
| 装完校验整棵树：版本、`index.html` 和它引用的本地资源 | 可用 | `tree_ok` | `drill.sh` 阶段 6 |
| 探测：端口由一个不是重启前的进程应答 401 或 200 | 可用 | `probe`、`port_owner` | `drill.sh` 阶段 3、7 |
| 回滚，钉住版本和原因，并发一条 macOS 通知 | 可用 | `rollback`、`notify`、`$STATE/pinned` | `drill.sh` 阶段 3、4 |
| `status` 一行给结论，外加 last change | 可用 | `status`、`state_line` | `drill.sh` 阶段 2、4 |
| 手动运行从 `~/.dsh/update/env` 读机器设置 | 可用 | 脚本开头 | `drill.sh` 阶段 8 |
| 单实例锁 | 可用 | `run`（`mkdir $STATE/lock`） | 人工 |
| 端到端验证：真 npm 安装、真 launchd、真 dsh web | 可用 | `drill.sh`，`QUICK=1` 只跑不额外安装的阶段 | 2026-12-08 全绿（macOS 26.5.1 arm64） |
| 与现有方案的差异 | 可用 | `README.md`「现有方案」 | 2026-12-08 调研，见 EVENTS |
| Linux / systemd timer | 计划 | — | — |
| 精确判断有没有 turn 在跑，替代 mtime | 计划 | — | — |
| 暂存安装再换目录 | 不做 | — | 残余风险见 README「已知边界」 |
| 回滚用本地快照 | 不做 | — | 同上 |
| 连续失败熔断 | 不做 | — | 代价是 registry 坏掉时每小时重试 |
| 宿主起不来时先安全模式 | 不做 | — | 回滚本体已能解决插件不兼容 |
| 成功和推迟的通知 | 不做 | — | 这两件事不打扰人，状态看 `status` |
