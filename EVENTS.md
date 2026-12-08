# EVENTS

带日期的事件日志：发布、故障、外部事件、关键决策。只追加，不改写。

## 2026-12-08

- **更正 · 「不做插件」顺手带出了「不做安装器」，这是两件事**。用户问要不要做成插件，回答里把「一行安装」归为「不是你的需求」。不对：用户不需要插件，但需要一条命令装好。剃刀时砍掉的 `install.sh` 带着 12 个环境变量和 `--dry-run`，砍它对；一个只认 label 的安装器是另一回事。同一次复盘还发现 `status` 有结论没动作、装完没有即时反馈，一并补上。
- **决策 · 不做成 dsh 插件**。插件住在要被重启的进程里，重启这一环做不干净：现有插件式更新器要么自己 kill 再拉起（和 KeepAlive 抢端口），要么等 dsh 退出（launchd 下永不生效），要么 `sudo systemctl restart`（macOS 没有）。做成插件还会丢掉「不往宿主装代码」和「不吃插件契约」两条。换到的是一行安装、界面、插件更新、跨平台，其中只有一行安装是真需求，用 `install.sh` 解决。
- **决策 · 旧树保留到新版被确认，下一轮删掉**。「确认」不需要另加计时：记录（`journal`）本来就只在新版应答后才删，所以「记录不在、旧树还在」就是已确认的证据，`reconcile` 开头三行即可。清了之后回滚要走网络，但那时已经没有可回滚的目标。
- **决策 · 关闭「精确判断 turn 在不在跑」**。查了证据：`/api/` 未鉴权 401；会话目录里只有日志和锁，没有状态；dsh-autoupdater 在进程内能拿 `agent/status`，但注释写明实测 turn 结束后 status 仍停留 `running`，它最后也退回 mtime。进程内外都没有更可靠的信号，重开条件是 dsh 暴露不随重启轮换的只读接口。
- **更正 · Linux 版的工作量**。之前写「只有 `restart` 和服务状态查询两处」，实际 launchd 相关的有 7 处（`launchctl` 两处、`lsof`、`stat -f`、`date -j`、`ps -o lstart`、`osascript`）。没有机器可验证，降为不做。
- **决策 · 状态变更按幂等性重写**。按「跑两遍会怎样、上一次在任何一点被杀会怎样」逐条过了一遍：① 原地 `npm i -g` 会在安装中途改运行中的树，被杀就留下半新半旧的目录；改成暂存加两次 rename，照 @henlii/dsh-update 的 `stagedNpmInstall` 和 `swapStagedTree`，第二次 rename 失败就把第一次挪回去。② 「装到一半」「换目录后重启前」「重启后没应答」三种被杀方式原来都没有记录；现在换目录到探测通过之间写 `journal`（from、to、旧 pid），下一次运行按磁盘和进程的现状决定：旧进程还在应答就撤销换目录，没人在应答就补做探测并回滚。③ 回滚原来要再跑一次 npm；现在旧树就是回滚来源，不碰网络，也顺手解决了「registry 不可用时回滚会失败」。④ 锁原来只看 pid 在不在；pid 被复用时会把活着的无关进程当成持锁者，现在还要求那个 pid 不比锁老。⑤ 记录和钉住的文件改成先写临时名再 rename。剃刀时砍掉的「暂存安装」和「快照回滚」又加回来了：当时砍它们是因为「只防一件事」，但幂等性要求每一步都可恢复，而它们正是让安装这一步可恢复的办法。代价是脚本从 199 行到 325 行，磁盘多占 1.4 GB。
- **踩坑 · macOS 的 `ps` 没有 `etimes`**。第一版锁判定用 `ps -o etimes` 算进程年龄，Linux 常见，macOS 的 `ps` 不认；改成 `ps -o lstart` 加 `date -j -f` 换算成 epoch。
- **踩坑 · launchd 释放 label 是异步的**。drill 里 `bootout` 之后立刻 `bootstrap` 同一个 label 会失败，报错只有一个笼统的「cannot bootstrap」；改成等 `launchctl print` 查不到 label 之后再 bootstrap。
- **决策 · 剃刀砍完之后，按体验优先补三处**。从「用的人」和「改的人」两个角度看：① `status` 原来只是几列数字，手动跑还要先带环境变量，否则服务那列是空的；现在 `state` 一行给结论，有 `last change`，机器设置从 `~/.dsh/update/env` 读，命令不用带前缀。② 回滚原来只写在日志里；现在钉住的文件带原因和时间，并发一条 macOS 通知（成功和推迟仍然不发）。③ drill 加 `QUICK=1`，改的时候能快速反馈。
- **决策 · 先查有没有现成的，没有再自己实现**。读了 16 个仓库的源码：无人值守的两个（dsh-self-upgrade、dsh-autoupdater）重启写死 systemd 加免密 sudo，macOS 上不重启也不升级本体；退出时应用的两个（lc23313、a1113622001）在 launchd 下不生效，且和 KeepAlive 抢；一键类的看门狗都是自己 kill 再拉起，不认 launchd；launchd 监督重启只有 dsh-update-status 和 dsh-daemon，而它们不更新本体。所以自己实现，范围只限没人做的那一段。
- **决策 · 砍掉通用化、罕见状态和通知**。环境变量默认值、安装器、plist 模板渲染只为分享存在；推迟告警和失败通知在 Tailscale 远程场景下看不到。脚本从 472 行降到 199 行。其中「暂存安装」「快照回滚」「pending 补做」三项在同一天的幂等性重写里以另一种形式加回，见上面第一条。
- **决策 · drill 从 12 阶段缩到 7 个**。健康检查失败改由 drill 自己的服务 wrapper 模拟，脚本里不再有 `DSH_UPDATE_HEALTH_CMD` 钩子；整树校验用从脚本里抽出的 `tree_ok` 做单元测试。
- **更正 · 不删公开仓库**。上一轮建议删仓库，是把「更新器要小」和「要不要公开」混成一件事。仓库不参与运行，不增加更新器的复杂度；「想法不新」只改变 README 的说法。
- **调研 · 做完才查同类，生态里已有十来个 dsh 更新器**（npm 搜索、GitHub 代码搜索、`awesome-dsh-plugin`、`awesome-deepseek-harness`、mydsh.dev 目录 42,774 条按 star 排序）。star 最高：dsh-update-checker 23、dsh-daemon 11、dsh-upgrade-guard 4、henlii/dsh-plugins 4、lc23313/dsh-autoupdate 3、frostming/dsh-auto-update 3。近 30 天下载量：dsh-update-checker 5770、@linxin666/dsh-update 3618（已弃用）、dsh-update-status 3059、@zhucy123/dsh-update 2056、dsh-update-plugin 1073、dsh-update-safe 999、dsh-update-manager 757、dsh-restart-autostart 588、@fffangchenghao/dsh-autoupdater 416、@henlii/dsh-update 190。
- **发现 · 原地 `npm i -g` 的两个坑**（@henlii/dsh-update 的事故记录）：npm 重装全局树先把目录 rename 成 `.<包名>-<随机串>`，隐藏目录已存在时 rename 失败，而 npm 中止前已经删掉运行中树的一部分（26110 个文件掉到 7251 个）；版本对得上不等于树完整，缺客户端 bundle 时 npm 仍退出 0。本机没有隐藏残留目录（2026-12-08 查过）。
- **调研 · 两个同名的 `dsh-update.sh`**：`QinpanWan/dsh-harmonyos-pc`（48 star，鸿蒙适配，终端手动）和 `dzerok2020/deepseek-harness-workspace`（越南语，手动，固定版本）。都不是无人值守。GitHub 代码搜索里没有引用 `@deepseek-ai/dsh` 的 launchd 定时 plist。
- **调研 · 官方没有本体自更新**。官方 README 只有开发用的 `pnpm install`；2026-09 的社区文章给出的办法是系统计划任务定时跑 `npm install -g`。
- **教训 · 先查同类再动手**。这个仓库是 2026-12-07 做完才查的，2026-12-08 补上。规则写在个人上下文里（立项前同分类找三个以上同类并写下差异），这次没执行。

## 2026-12-07

- **决策 · 更新器是独立 LaunchAgent，不在 dsh web 里跑**。它触发的重启会杀掉 dsh web 进程，所以它必须活过这次重启。
- **决策 · 空闲守卫用会话文件 mtime，不用 HTTP API**。dsh 的会话接口没有文档、鉴权 token 每次重启轮换，跨版本不可靠；`~/.dsh/sessions/**/session.v4.jsonl.zstd` 的 mtime 是版本无关的信号。代价：超过 120 分钟无写入的静默长任务会被打断；触发间隔短于 120 分钟的定时任务会让更新一直推迟。
- **决策 · npm 安装失败不钉版本，健康检查失败才钉**。前者是网络问题，下次重试；后者是版本问题，不重试。
- **决策 · 只装严格更新的 semver**。`latest` 现在指向 rc；机器上如果已经是更高的 alpha，按「不相等就装」会被降级回 rc。
- **实测 · dsh 安装体积和耗时**：`npm i -g @deepseek-ai/dsh@0.2.2-rc.4` 到空前缀 60 秒、1.4 GB；缓存命中后重装 25 到 30 秒。
- **实测 · dsh web 干净退出后 launchd 不拉起**（`KeepAlive: SuccessfulExit: false`）。更新器因此只在服务 running 时动手，不负责把停掉的服务拉起来。
- **踩坑 · 隔离 dsh 实例要用 `DSH_HOME`，不是 `HOME`**。用 `HOME=/tmp/...` 起第二个实例，它仍然用了真实的 `~/.dsh`。`DSH_HOME=/tmp/...` 才是真隔离。`drill.sh` 用的是后者。
- **踩坑 · 自定义健康检查命令不会等端口**。旧的 `DSH_UPDATE_HEALTH_CMD` 返回 0 就立刻算通过。这个钩子已经删掉。
