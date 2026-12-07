# EVENTS

带日期的事件日志：发布、故障、外部事件、关键决策。只追加，不改写。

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
