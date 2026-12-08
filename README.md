# dsh-auto-update

让 macOS 上的 DeepSeek Harness（`@deepseek-ai/dsh`）自己跟住 npm 上的 `latest`：每小时查一次，有更新就装，装完重启 `dsh web`；只在没有会话在跑时动手，新版起不来就自动装回上一版。

一个 shell 脚本加一个 launchd job。没有守护进程，没有额外依赖：只用系统自带的 sh / launchctl / curl / lsof，和 dsh 本身要求的 node / npm。

## 为什么不是 `npm i -g @deepseek-ai/dsh@latest` 加重启

这条命令有四个失败路径，脚本每个都处理了：

| 失败路径 | 后果 | 这里的处理 |
| --- | --- | --- |
| 重启会杀掉所有正在跑的会话 | 长任务被腰斩 | `~/.dsh/sessions` 下任何文件 N 分钟内被写过就不更新；一直不空闲就永远不更新 |
| 新版本起不来 | 人在外面，服务没了 | 重启后探测 HTTP 墙和端口归属；不通过就装回上一版再重启，并把坏版本钉住不再重试 |
| npm 装到一半失败 | 目录半新半旧 | 版本从磁盘读回、跑一次 `bin.js --version` 才重启；没动到目录就不重启；下次运行补做 |
| 机器上已经是更新的预发布版 | 被 `latest` 降级 | 只装严格更新的 semver |

## 现有方案

同一件事在 dsh 生态里已经有十来个项目在做（2026-12-08 查 npm、GitHub 代码搜索、两份 awesome 列表和 mydsh.dev 目录）。本仓库不是第一个。star 最高的是 dsh-update-checker（23）和 dsh-daemon（11）；近 30 天下载量最高的是 dsh-update-checker（5770）和 dsh-update-status（3059）。

| 项目 | 无人值守 | 重启方式 | 回滚 | 空闲判断 |
| --- | --- | --- | --- | --- |
| [dsh-update-checker](https://github.com/Airmetro/dsh-update-checker) | 否，一键 | 自带看门狗脚本，杀 PID 加端口 | `@deepseek-ai` 整树快照，可离线 | 无 |
| [dsh-daemon](https://github.com/chenkai2/dsh-daemon) | 只更新它自己 | launchd、systemd 或 cron 看门狗 | 无 | 无 |
| [dsh-update-status](https://github.com/idoall/dsh-update-status) | 否，只给命令 | 生成 launchd 或 systemd 用户服务，受监督重启 | 无 | 重启前列出在跑的东西 |
| [dsh-self-upgrade](https://github.com/raomaiping-hash/dsh-self-upgrade) | 是，每 30 分钟 | `systemd-run` 加免密 sudo | 不支持 | 无后台任务，会话日志 2 分钟无写入 |
| [dsh-autoupdater](https://github.com/niubi6668889595/dsh-autoupdater) | 是，四种调度 | 免密 `sudo systemctl restart`；探测不到 systemd（含 macOS）就只暂存 | 无 | 会话日志 2 分钟无写入，无运行中 Agent |
| [dsh-autoupdate](https://github.com/lc23313/dsh-autoupdate) | 可选，默认手动 | 不重启，dsh 退出时由脱机 helper 应用 | 有，双重校验后回滚 | 无 |
| [dsh-update-safe](https://github.com/zudazhuang/dsh-update-safe) | 是，每日时段，默认关 | 监督脚本 | 快照恢复 | 空闲够久，源码干净 |
| [@henlii/dsh-update](https://github.com/henlii/dsh-plugins) | 否 | systemd 或其他 | 暂存换目录 | 无 |
| [dsh-restart-autostart](https://github.com/felixpu/dsh-restart-autostart) | 否 | launchd、systemd 或 Windows 服务 | 先安全模式隔离插件，再回滚本体 | 无 |
| [dsh-upgrade-guard](https://github.com/wqx11235/dsh-upgrade-guard) | 不更新，只做升级前后的检查 | 切端口前在测试端口冒烟 | 无 | 无 |

和它们相比，本仓库的区别只有三点：

1. **不是 dsh 插件**。宿主的插件契约在 0.1.x 到 0.2.x 之间多次破坏（dsh-upgrade-guard 的 README 列了五个版本），插件式更新器自己也可能起不来。这里是宿主外的 sh 加 launchd，不往宿主里装第三方代码。
2. **无人值守，而且在 macOS 上真的重启**。dsh-self-upgrade 和 dsh-autoupdater 靠免密 sudo 的 systemd 重启，探测不到 systemd（macOS 就是）就只暂存不重启；dsh-update-status 能生成 launchd 服务做受监督重启，但不更新本体。
3. **不需要 sudo**，也不写系统级配置。

其余的点子（会话日志 mtime 判断空闲、装完校验、失败回滚、钉住坏版本、helper 活过重启）都有人做过。能抄的四条记在 [TODO.md](TODO.md)。

## 一次运行做什么

1. 服务没加载或没在跑：什么都不做，退出。
2. 读磁盘上的版本；目录读不出来或二进制跑不起来：用 `last_good` 修复。
3. 上次装完没来得及重启（状态里留着 `pending`）：补做重启。
4. 读 registry 上通道指向的版本；不比现在新就退出。
5. 新版被钉住（之前健康检查没过）：跳过。
6. 会话树不空闲：推迟并记下时间；超过 `DSH_UPDATE_ALERT_HOURS` 发一次 macOS 通知。
7. 空闲：`npm i -g` 装新版，重启服务，探测；不通过就回滚。

## 前置条件

- macOS（用 launchd）。
- `dsh web` 已经作为 LaunchAgent 在跑，label 已知。最小 plist：

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>com.example.dsh-web</string>
    <key>ProgramArguments</key>
    <array>
        <string>/opt/homebrew/bin/node</string>
        <string>/opt/homebrew/lib/node_modules/@deepseek-ai/dsh/lib/bin.js</string>
        <string>--profile</string>
        <string>web</string>
        <string>--no-open</string>
    </array>
    <key>KeepAlive</key>
    <dict>
        <key>SuccessfulExit</key>
        <false/>
    </dict>
    <key>StandardOutPath</key>
    <string>/Users/you/.dsh/logs/web.log</string>
    <key>StandardErrorPath</key>
    <string>/Users/you/.dsh/logs/web.log</string>
</dict>
</plist>
```

`KeepAlive` 用 `SuccessfulExit: false`：崩溃才拉起，干净退出就躺着。更新 job 只重启，不负责把停掉的服务拉起来。

## 安装

```sh
git clone https://github.com/ttxs69/dsh-auto-update.git
cd dsh-auto-update
DSH_UPDATE_LABEL=com.example.dsh-web ./install.sh
```

`install.sh` 渲染 plist、把脚本装到 `~/.dsh/bin/dsh-update.sh`、加载 job，然后打印状态。`./install.sh --dry-run` 只打印渲染结果。已装过再跑一次就是重装。

## 日常操作

```sh
~/.dsh/bin/dsh-update.sh status        # job 状态、已装版本、通道版本、是否空闲、最近日志
~/.dsh/bin/dsh-update.sh check         # 只读检查，不看日志
~/.dsh/bin/dsh-update.sh run           # 立刻跑一次（有更新且空闲才会动）
~/.dsh/bin/dsh-update.sh run --force   # 忽略空闲守卫
~/.dsh/bin/dsh-update.sh log           # 跟日志
~/.dsh/bin/dsh-update.sh uninstall     # 卸载 job（脚本、状态、日志保留）
```

## 配置

全部是环境变量。`install.sh` 把它们写进 plist，所以改配置就是改 `~/.dsh/launchd/<job label>.plist`，再跑一次 `install.sh`。

| 变量 | 默认 | 含义 |
| --- | --- | --- |
| `DSH_UPDATE_LABEL` | `com.example.dsh-web` | 要重启的 dsh web 服务的 launchd label |
| `DSH_UPDATE_JOB_LABEL` | `com.example.dsh-update` | 更新 job 自己的 label |
| `DSH_UPDATE_PORT` | `3080` | dsh web 的端口 |
| `DSH_UPDATE_CHANNEL` | `latest` | 跟哪个 dist-tag：`latest` / `next` / `alpha` |
| `DSH_UPDATE_IDLE_MIN` | `120` | 会话树安静多少分钟才允许重启 |
| `DSH_UPDATE_ALERT_HOURS` | `48` | 推迟多久后发一次通知 |
| `DSH_UPDATE_PREFIX` | `npm prefix -g` | 装 dsh 的 npm 全局前缀 |
| `DSH_UPDATE_NODE` / `DSH_UPDATE_NPM` | PATH 上的 node / npm | 绝对路径 |

## 验证

`./drill.sh` 在临时目录里装两个真实的 dsh 版本、起一个真实的 `dsh web`（`DSH_HOME` 隔离，备用端口），逐项断言：

| 场景 | 断言 |
| --- | --- |
| semver | 10 组用例，含 rc.10 高于 rc.9、alpha 不被 latest 降级 |
| 会话刚被写过 | 推迟，退出码 0 |
| `--force` | 升级、重启、pid 变化、last_good 更新 |
| 新版健康检查失败 | 回滚到旧版、钉住坏版本、退出码 1、服务真实可用 |
| 被钉住的版本 | 不重试 |
| npm 失败且没动目录 | 不重启（pid 和 runs 不变）、不钉版本 |
| 目录被破坏 | 用 last_good 修复 |
| 上次没来得及重启 | 补做重启 |
| 服务已停 / 未加载 | 什么都不做 |
| registry 读不到 | 跳过 |
| 锁被占用 / 陈旧 | 跳过 / 清掉后继续 |

已跑通的环境：macOS 26.5.1（arm64）、node v26.7.0、npm 11.19.0、dsh 0.2.2-rc.4 升 0.2.2-rc.5。整个 drill 约 5 分钟；临时目录里是 dsh 的一个完整解包，约 1.4 GB，结束后删除（`KEEP=1` 保留）。

作者本机生产环境跑的就是这份 `dsh-update.sh`，只是 plist 里的 label 是自己的。

## 已知边界

- 空闲判断是文件 mtime。超过 `DSH_UPDATE_IDLE_MIN` 没有任何写入的长任务会被打断；触发间隔短于这个值的定时任务会让更新一直 pending（通知一次，或 `run --force`）。
- 健康检查只到「HTTP 墙返回 401 或 200，端口属于一个新的 dsh 进程」。新版能启动但插件坏掉，不会回滚。
- 安装是原地 `npm i -g`，校验只有版本和 `bin.js --version`。npm 中断或树缺前端资源时，可能得到版本正确但页面白屏的安装（@henlii/dsh-update 记录过真实事故）。改进见 [TODO.md](TODO.md)。
- 回滚靠 npm 缓存（`--prefer-offline`）或 registry。两者都不可用时服务会停，日志记 `CRITICAL` 并发通知。
- 通知是 macOS 本地通知（best effort）。人在外面时看 `status` 或日志。
- 只管 `dsh web`。TUI、headless 之类不受影响。
- npm 安装会以你的用户身份执行包自带的安装脚本，这是 npm 的常规信任模型；整个流程不用 sudo。

## 目录

```
dsh-update.sh                      更新器本体（run / check / status / install / uninstall / log）
install.sh                         渲染 plist、装脚本、加载 job
launchd/dsh-update.plist.template  job 的 plist 模板
drill.sh                           端到端验证
drill/health-seam.sh               drill 用：只在指定版本时算健康
drill/npm-fake.sh                  drill 用：registry 能读、安装必失败
```

## 许可证

MIT
