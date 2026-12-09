# TODO

按执行顺序。每条带前置结论或已知坑。

## 进行中

（无）

## 计划

- [ ] 1. 删掉 `dsh-update.sh`。前置结论：Rust 版已经本机实装、drill 62 条全绿，和 sh 版跑的是同一套断言。保留一个版本周期只是为了对照；下次动这个仓库时删掉，同时去掉 `drill.sh` 的 `IS_SH` 分支和 README 目录里那一行。

## 不做（决定日期和理由保留）

- **精确判断有没有 turn 在跑，替代 mtime 空闲检查**（2026-12-08 关闭）。`/api/` 未鉴权返回 401，token 每次重启轮换；会话目录里只有 `session.v4.jsonl.zstd` 和 `session.lock`，没有状态字段。进程内也拿不到更可靠的信号：dsh-autoupdater 能拿到 `agent/status`，但它的注释写明实测「turn 结束后 status 仍停留 running」，最后也退回了 mtime。重开条件：dsh 暴露一个不随重启轮换的只读接口。
- **用 `schedule.json` 算空闲窗口**（2026-12-09 关闭）。`~/.dsh/storages/schedule.json` 里 7 条任务全是 `kind: after` 的一次性延时任务，`scheduledAt` 全在十月底，早触发过了；没有一条 `rrule`。周期任务才有「下次几点」，而这台机器上一条都没有。重开条件：真的有一条 `kind: rrule` 的任务，且它的间隔短于 120 分钟。
- **读启动日志补插件检查**（2026-12-09 证伪）。`dsh web` 启动只打印一行 URL；`SKIPPED` / `DEGRADED` 是 dsh-upgrade-guard 从浏览器页面的 `window.__DSH_BOOT__` 算出来的，那个对象是服务端注入的，`GET /` 先过 401。要读它更新器就得拿 launch token 换 cookie，也就是持有一个能登录 dsh 的凭据。已知边界「新版能启动但插件坏掉不回滚」的真解法只有起第二个实例，拒了。
- **留 tarball 当回滚来源**（2026-12-09 证伪）。`@deepseek-ai/dsh` 的 tarball 只有 2.2 MB、536 个文件、不含 `node_modules/`；1.3 GB 的安装树是 339 个 `@deepseek-ai/*` 依赖包，npm 安装时各自拉。留 tarball 留不下能回滚的东西；能重放的是 npm cache，`--prefer-offline` 已经在用。
- **Linux 版**（2026-12-08 降为不做）。launchd 相关的有 `launchctl`、`lsof`、`osascript` 三处外部命令，加上 `Tm` 结构体按 macOS 的 `libc` 布局写的；没有 Linux 机器可验证。重开条件：真的有一台 Linux 机器要装。
- 做成 dsh 插件（2026-12-08 决定）。插件住在要被重启的进程里，重启这一环做不干净；而且会丢掉「不往宿主装代码」和「不吃插件契约」两条。重开条件：dsh 提供由宿主协调 supervisor 的正式重启接口。
- 连续失败熔断。registry 坏掉时每小时重试一次，代价可接受。
- 宿主起不来时先安全模式。回滚本体本身就能解决插件不兼容。
- 测试端口冒烟。要起第二个带真实 profile 的实例，会重复连 QQ bot。
- 成功和推迟的通知。回滚和 CRITICAL 的通知已经做了；这两件事不打扰人，状态看 `status`。
- 通用化到别的平台。`install.sh` 只认 macOS 加 launchd 加 npm 全局。

## 已完成

- [x] 脚本、plist 模板、drill；本机实装，drill 全绿（2026-12-07）
- [x] 调研现有方案，写进 README 和 EVENTS（2026-12-08）
- [x] 按剃刀重写成单文件脚本，仓库去掉 install.sh 和旧 drill 辅助脚本（2026-12-08）
- [x] 按体验优先补三处：`status` 给结论行和 last change、手动运行读 `~/.dsh/update/env`、回滚带原因并通知（2026-12-08）
- [x] 按幂等性重写状态变更：暂存安装、两次 rename、日志记录、对账步骤、陈旧锁判定；drill 加四个「上一次停在这里」阶段（2026-12-08）
- [x] 旧树的清理策略：确认后的下一轮删掉；drill 加阶段 6b（2026-12-08）
- [x] 安装回到一条命令（`install.sh` 只认 label，当场跑一次）；`status` 带下一步；不做成插件的决策（2026-12-08）
- [x] 用 Rust 重写；drill 用 `UPDATER` 同时测两个版本，各 62 条全绿；本机换成二进制；sh 版停用保留（2026-12-08）
- [x] Release 二进制加 `SHA256SUMS`，`install.sh` 不再需要 cargo（2026-12-09）
- [x] 架构文档 `ARCHITECTURE.md`，README 和 AGENTS.md 链过去（2026-12-09）
