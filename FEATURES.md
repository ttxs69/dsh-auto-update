# FEATURES

功能清单：每条写明它做什么、在哪实现、怎么验证。状态：可用 · 实验性 · 进行中 · 计划 · 不做。

| 功能 | 状态 | 实现 | 验证 |
| --- | --- | --- | --- |
| 每小时检查 `latest`，有更新就装并重启 dsh web | 可用 | `dsh-update.sh` `run`、`apply`；plist `StartInterval` | `drill.sh` 阶段 6 |
| 不降级：只装严格更新的 semver | 可用 | `newer` | `drill.sh` 阶段 1 |
| 空闲检查：会话树 120 分钟内有写入就不动 | 可用 | `run`（`find -mmin`），`--force` 跳过 | `drill.sh` 阶段 2 |
| 暂存安装、整树校验、两次 rename 换目录；运行中的树全程不被碰 | 可用 | `install_staged`、`tree_complete`、`tree_ok` | `drill.sh` 阶段 5、6 |
| 探测：端口由一个不是重启前的进程应答 401 或 200 | 可用 | `probe`、`port_owner` | `drill.sh` 阶段 3、6 |
| 回滚：旧树换回去，不碰网络；钉住版本和原因；发一条 macOS 通知 | 可用 | `fail`、`apply`（`PREV` 分支）、`notify` | `drill.sh` 阶段 3、4 |
| 对账：换目录后重启前被杀则撤销；重启后没应答被杀则回滚；换到一半被杀则挪回旧树 | 可用 | `reconcile`、`journal` | `drill.sh` 阶段 7、8、9 |
| 旧树保留到新版被确认，下一轮删掉 | 可用 | `reconcile` 开头 | `drill.sh` 阶段 6b |
| 记录和钉住的文件先写临时名再 rename | 可用 | `put` | 人工 |
| 陈旧锁：pid 不在或比锁还老就清掉 | 可用 | `lock`、`lock_holder` | `drill.sh` 阶段 10 |
| `status` 一行给结论和下一步（pinned 删哪个文件、等空闲可 `--force`、读不到会重试），previous 带体积 | 可用 | `status`、`state_line` | `drill.sh` 阶段 2、4 |
| 一条命令安装：自己找 label、node、npm、前缀，渲染 plist，加载 job，当场跑一次 | 可用 | `install.sh` | 本机实装；label 发现对一个和多个候选都试过 |
| 手动运行从 `~/.dsh/update/env` 读机器设置 | 可用 | 脚本开头 | `drill.sh` 阶段 11 |
| 端到端验证：真 npm 安装、真 launchd、真 dsh web | 可用 | `drill.sh`、`drill/service.sh`，`QUICK=1` 只跑不额外安装的阶段 | 2026-12-08 全绿（macOS 26.5.1 arm64） |
| 与现有方案的差异 | 可用 | `README.md`「现有方案」 | 2026-12-08 调研，见 EVENTS |
| 精确判断有没有 turn 在跑，替代 mtime | 不做 | — | 进程内外都没有比 mtime 更可靠的信号，见 TODO |
| Linux / systemd timer | 不做 | — | 没有机器可验证，见 TODO |
| 回滚用本地快照 | 可用 | 旧树就是快照（`PREV`） | `drill.sh` 阶段 3 |
| 连续失败熔断 | 不做 | — | 代价是 registry 坏掉时每小时重试 |
| 宿主起不来时先安全模式 | 不做 | — | 回滚本体已能解决插件不兼容 |
| 成功和推迟的通知 | 不做 | — | 这两件事不打扰人，状态看 `status` |

