# PROGRESS

已完成的工作，按时间倒序。每条带 commit，细节看 commit 本身；待办看 [TODO.md](TODO.md)，功能清单看 [FEATURES.md](FEATURES.md)，带日期的事件看 [EVENTS.md](EVENTS.md)。

## 2026-12-07

- **初始版本：检查 latest、升级、重启、健康检查、回滚**（`PENDING_HASH`）：一个 POSIX sh 脚本加 launchd job。四个失败路径（重启杀会话、新版起不来、装到一半、预发布版被降级）各有对应处理，取舍见 README 和 EVENTS。`drill.sh` 12 个阶段全绿：macOS 26.5.1 arm64、node v26.7.0、npm 11.19.0、dsh 0.2.2-rc.4 升 0.2.2-rc.5。
