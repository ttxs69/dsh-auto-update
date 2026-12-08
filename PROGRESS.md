# PROGRESS

已完成的工作，按时间倒序。每条带 commit，细节看 commit 本身；待办看 [TODO.md](TODO.md)，功能清单看 [FEATURES.md](FEATURES.md)，带日期的事件看 [EVENTS.md](EVENTS.md)。

## 2026-12-08

- **安装回到一条命令**（`PENDING_HASH5`）：`install.sh` 只问 dsh web 的 launchd label，自己找 node、npm、前缀，渲染 plist，加载 job，当场跑一次检查再打印 `status`。剃刀时砍掉的安装器以「只认一个参数」的形式回来。`status` 的结论行后面跟上能做的事（pinned 删哪个文件、等空闲可 `--force`、读不到会重试），`previous` 带体积。
- **TODO 清零**（`c0683ba`）：旧树的清理策略做掉，确认后的下一轮删掉（drill 阶段 6b）；「精确判断 turn 在不在跑」关闭，证据表明进程内外都没有比 mtime 更可靠的信号；Linux 版降为不做，launchd 相关处有 7 处且没有机器可验证。
- **按幂等性重写状态变更**（`79a27ed`）：每个改状态的操作都从磁盘上现在的状态收敛。安装改成暂存加两次 rename，运行中的树全程不被碰，旧树留作回滚来源（不碰网络）；换目录到探测通过之间写一条记录（`journal`），下一次运行按它决定补完还是撤销；记录和钉住的文件先写临时名再 rename；锁按「pid 还在且不比锁老」判定陈旧。drill 从 8 阶段扩到 11 个，新增四个「上一次停在这里」阶段和「跑两遍」。
- **体验优先的三处修补**（`97745ce`）：从用的人和改的人两个角度看了一遍剃刀剃完的脚本。`status` 现在有一行结论（up to date / update pending / pinned / registry unreadable）和 last change；手动运行从 `~/.dsh/update/env` 读机器设置，不用带环境变量；回滚把原因和时间写进钉住的文件并发一条 macOS 通知。drill 加 `QUICK=1` 和第 8 阶段。
- **按剃刀重写**（`9edd518`）：先查有没有现成的（读了 16 个仓库的源码），结论是没有，自己实现的范围只限 launchd 上的触发、空闲检查、重启、探测、回滚。脚本从 472 行降到 199 行，去掉通用化、罕见状态分支和通知；新增整树校验和 npm 残留目录拒绝。
- **调研现有方案**（`7a9f37d`）：README 加「现有方案」一节，TODO 记下要抄和不要抄的，EVENTS 记调研结论和漏查的教训。
- **初始版本**（`44297a0`）：一个 POSIX sh 脚本加 launchd job，12 个 drill 阶段 50 条断言全绿。

## 2026-12-07

- **初始版本：检查 latest、升级、重启、健康检查、回滚**（`44297a0`）：一个 POSIX sh 脚本加 launchd job。四个失败路径（重启杀会话、新版起不来、装到一半、预发布版被降级）各有对应处理，取舍见 README 和 EVENTS。`drill.sh` 12 个阶段全绿：macOS 26.5.1 arm64、node v26.7.0、npm 11.19.0、dsh 0.2.2-rc.4 升 0.2.2-rc.5。
