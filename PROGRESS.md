# PROGRESS

已完成的工作，按时间倒序。每条带 commit，细节看 commit 本身；待办看 [TODO.md](TODO.md)，功能清单看 [FEATURES.md](FEATURES.md)，带日期的事件看 [EVENTS.md](EVENTS.md)。

## 2026-12-08

- **体验优先的三处修补**（`PENDING_HASH2`）：从用的人和改的人两个角度看了一遍剃刀剃完的脚本。`status` 现在有一行结论（up to date / update pending / pinned / registry unreadable）和 last change；手动运行从 `~/.dsh/update/env` 读机器设置，不用带环境变量；回滚把原因和时间写进钉住的文件并发一条 macOS 通知。drill 加 `QUICK=1`（约 90 秒）和第 8 阶段。
- **按剃刀重写**（`9edd518`）：先查有没有现成的（读了 16 个仓库的源码），结论是没有，自己实现的范围只限 launchd 上的触发、空闲检查、重启、探测、回滚。脚本从 472 行降到 199 行（含注释和 17 行的 semver 比较），去掉通用化、罕见状态分支和通知；新增整树校验和 npm 残留目录拒绝。drill 从 12 阶段缩到 7 个，健康失败改由 drill 自己的服务 wrapper 模拟。仓库去掉 install.sh 和两个 drill 辅助脚本。本机已换成新脚本。
- **调研现有方案**（`7a9f37d`）：README 加「现有方案」一节，TODO 记下要抄和不要抄的，EVENTS 记调研结论和漏查的教训。
- **初始版本**（`44297a0`）：一个 POSIX sh 脚本加 launchd job，12 个 drill 阶段 50 条断言全绿。

## 2026-12-07

- **初始版本：检查 latest、升级、重启、健康检查、回滚**（`44297a0`）：一个 POSIX sh 脚本加 launchd job。四个失败路径（重启杀会话、新版起不来、装到一半、预发布版被降级）各有对应处理，取舍见 README 和 EVENTS。`drill.sh` 12 个阶段全绿：macOS 26.5.1 arm64、node v26.7.0、npm 11.19.0、dsh 0.2.2-rc.4 升 0.2.2-rc.5。
