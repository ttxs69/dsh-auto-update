# EVENTS

带日期的事件日志：发布、故障、外部事件、关键决策。只追加，不改写。

## 2026-12-08

- **调研 · 做完才查同类，生态里已有十来个 dsh 更新器**（npm 搜索、GitHub 代码搜索、`awesome-dsh-plugin`、`awesome-deepseek-harness`、mydsh.dev 目录 42,774 条按 star 排序）。star 最高：dsh-update-checker 23、dsh-daemon 11、dsh-upgrade-guard 4、henlii/dsh-plugins 4、lc23313/dsh-autoupdate 3、frostming/dsh-auto-update 3。近 30 天下载量：dsh-update-checker 5770、@linxin666/dsh-update 3618（已弃用）、dsh-update-status 3059、@zhucy123/dsh-update 2056、dsh-update-plugin 1073、dsh-update-safe 999、dsh-update-manager 757、dsh-restart-autostart 588、@fffangchenghao/dsh-autoupdater 416、@henlii/dsh-update 190。无人值守的只有 dsh-self-upgrade（每 30 分钟）和 dsh-autoupdater（四种调度），两个都靠免密 sudo 的 systemd 重启，探测不到 systemd（macOS 就是）就只暂存不重启；launchd 的受监督重启由 dsh-update-status 提供，但它不更新本体；lc23313/dsh-autoupdate 有回滚、健康检查和熔断，但只在 dsh 退出时应用，不重启。结论：macOS 加 launchd 加免 sudo 加无人值守加回滚这个组合没有现成的，但每个点子都有人做过。README 加「现有方案」一节，TODO 记下要抄的四条。
- **发现 · 原地 `npm i -g` 的两个坑**（@henlii/dsh-update 的事故记录）：npm 重装全局树先把目录 rename 成 `.<包名>-<随机串>`，隐藏目录已存在时 rename 失败，而 npm 中止前已经删掉运行中树的一部分（26110 个文件掉到 7251 个）；版本对得上不等于树完整，缺客户端 bundle 时 npm 仍退出 0。我们的校验只有版本加 `bin.js --version`，HTTP 探测也发现不了白屏。本机没有隐藏残留目录（2026-12-08 查过）。记入 TODO 1、2。
- **调研 · 两个同名的 `dsh-update.sh`**：`QinpanWan/dsh-harmonyos-pc`（48 star，鸿蒙适配，终端手动 check/patch/install/rollback，装完还要给 dsh 内部打兼容补丁）和 `dzerok2020/deepseek-harness-workspace`（越南语，手动，固定版本，备份 profile 的四个文件）。都不是无人值守。GitHub 代码搜索里没有引用 `@deepseek-ai/dsh` 的 launchd 定时 plist。
- **调研 · 官方没有本体自更新**。官方 README 只有开发用的 `pnpm install`；2026-09 的社区文章给出的办法是系统计划任务定时跑 `npm install -g`。
- **教训 · 先查同类再动手**。这个仓库是 2026-12-07 做完才查的，2026-12-08 补上。规则写在个人上下文里（立项前同分类找三个以上同类并写下差异），这次没执行。

## 2026-12-07

- **决策 · 更新器是独立 LaunchAgent，不在 dsh web 里跑**。它触发的重启会杀掉 dsh web 进程，所以它必须活过这次重启。
- **决策 · 空闲守卫用会话文件 mtime，不用 HTTP API**。dsh 的会话接口没有文档、鉴权 token 每次重启轮换，跨版本不可靠；`~/.dsh/sessions/**/session.v4.jsonl.zstd` 的 mtime 是版本无关的信号。代价：超过 120 分钟无写入的静默长任务会被打断；触发间隔短于 120 分钟的定时任务会让更新一直 pending。
- **决策 · npm 安装失败不钉版本，健康检查失败才钉**。前者是网络问题，下次重试；后者是版本问题，不重试。
- **决策 · 只装严格更新的 semver**。`latest` 现在指向 rc；机器上如果已经是更高的 alpha，按「不相等就装」会被降级回 rc。
- **决策 · 不为新版做「装到 staging 前缀先试跑」**。实测 dsh 解包后 1.4 GB、装一次 25 到 60 秒，试跑要装两遍；重启后探测加回滚已经覆盖同样的失败，代价只是失败时多一两分钟。
- **实测 · dsh 安装体积和耗时**：`npm i -g @deepseek-ai/dsh@0.2.2-rc.4` 到空前缀 60 秒、1.4 GB；缓存命中后重装 25 到 30 秒。
- **实测 · dsh web 干净退出后 launchd 不拉起**（`KeepAlive: SuccessfulExit: false`）。更新器因此只在服务 running 时动手，不负责把停掉的服务拉起来。
- **踩坑 · 隔离 dsh 实例要用 `DSH_HOME`，不是 `HOME`**。用 `HOME=/tmp/...` 起第二个实例，它仍然用了真实的 `~/.dsh`（打印了真实启动 URL，碰了 `~/.dsh/profiles/web`）。`DSH_HOME=/tmp/...` 才是真隔离：新建 profile 树，5 秒起服务，不碰真实会话。`drill.sh` 用的是后者。
- **踩坑 · 自定义健康检查命令不会等端口**。`DSH_UPDATE_HEALTH_CMD` 返回 0 就立刻算通过，drill 里出现过「脚本说 OK、curl 还要再等几秒」；所以 drill 在回滚后另用真实 HTTP 探测确认服务可用。
