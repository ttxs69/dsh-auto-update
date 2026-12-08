# dsh-auto-update

让 macOS 上的 DeepSeek Harness（`@deepseek-ai/dsh`）自己跟住 npm 的 `latest`。launchd 每小时跑一个 sh 脚本：有更新就装，装完重启 `dsh web`；只在没有会话在跑时动手，新版起不来就装回上一版并告诉你。

不用 sudo，不往 dsh 里装插件。依赖只有系统自带的 sh、launchctl、curl、lsof，和 dsh 本身要的 node、npm。

## 一次运行做什么

1. 服务没在跑就退出。
2. 读 npm 的 `latest`；不比本地新就退出。按 semver 比，不会把更高的 alpha 降回 rc。
3. 这个版本上次没起来过（被钉住）就退出。
4. `$DSH_HOME/sessions` 下任何文件 120 分钟内被写过就退出。`--force` 跳过这一条。
5. npm 旁边有隐藏的 `.dsh-*` 目录（上次安装被打断留下的）就拒绝安装。
6. `npm i -g` 装新版，校验版本和 Web 前端（`index.html` 和它引用的本地资源）。
7. `launchctl kickstart -k` 重启；端口要由一个不是重启前的进程应答 401 或 200。
8. 不应答就装回上一版再重启，把坏版本连同原因钉住，并发一条通知。

## 安装

```sh
cp dsh-update.sh ~/.dsh/bin/dsh-update.sh
mkdir -p ~/.dsh/update
printf 'DSH_UPDATE_LABEL=com.example.dsh-web\n' > ~/.dsh/update/env   # 你机器上 dsh web 的 launchd label
sed -e "s|@@HOME@@|$HOME|g" \
    -e "s|@@SCRIPT@@|$HOME/.dsh/bin/dsh-update.sh|g" \
    -e "s|@@JOB_LABEL@@|com.example.dsh-update|g" \
    -e "s|@@NODE_DIR@@|$(dirname "$(command -v node)")|g" \
    launchd/dsh-update.plist.template > ~/Library/LaunchAgents/com.example.dsh-update.plist
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.example.dsh-update.plist
```

`~/.dsh/update/env` 是给手动运行用的：launchd 的 job 和你手敲的命令读同一份机器设置，所以 `status` 不用带环境变量。端口不是 3080、前缀不是 `/opt/homebrew` 时，在同一个文件里加 `DSH_UPDATE_PORT=` 或 `DSH_UPDATE_PREFIX=`。

卸载：

```sh
launchctl bootout gui/$(id -u)/com.example.dsh-update
rm ~/Library/LaunchAgents/com.example.dsh-update.plist
```

## 日常

```sh
~/.dsh/bin/dsh-update.sh status          # 一眼看出状态
~/.dsh/bin/dsh-update.sh run             # 立刻跑一次
~/.dsh/bin/dsh-update.sh run --force     # 忽略空闲检查
```

`status` 的输出：

```
installed    0.2.2-rc.5
latest       0.2.2-rc.6
state        update pending: 0.2.2-rc.5 -> 0.2.2-rc.6, waiting for 120 quiet minutes
pinned       0.2.2-rc.6 the service did not answer after restart (2026-12-08 03:12)
last change  2026-12-08 03:12 OK: 0.2.2-rc.6 is live on :3080
service      com.example.dsh-web: running
log          /Users/you/.dsh/logs/update.log
```

`state` 一行就是结论：up to date、update pending（还差什么）、pinned、registry unreadable。`last change` 是日志里最后一条不是例行「up to date」的行。

回滚和「服务没起来」会发一条 macOS 通知；成功和推迟不发。

## 现有方案

同一件事在 dsh 生态里已经有十来个项目在做（2026-12-08 读了头部几个的源码）。本仓库不是第一个，区别只有三点：不是 dsh 插件；无人值守且在 macOS 上真的重启；不需要 sudo。

| 项目 | 自动检查 | 更新本体 | 重启 | 在 macOS 加 launchd 上的硬伤 |
| --- | --- | --- | --- | --- |
| [dsh-self-upgrade](https://github.com/raomaiping-hash/dsh-self-upgrade) | 30 分钟 | `sudo npm i -g` | `sudo systemd-run … systemctl restart` | 要 sudo 免密；版本源是 GitHub 最新 release；没有回滚 |
| [dsh-autoupdater](https://github.com/niubi6668889595/dsh-autoupdater) | 四种调度 | 无 systemd 就拒绝 | `sudo systemctl restart` | 不升级本体 |
| [dsh-autoupdate](https://github.com/lc23313/dsh-autoupdate) | 6 小时 | dsh 退出后才装 | 没有重启代码 | launchd 下 dsh 不退出 |
| [dsh-auto-update](https://github.com/a1113622001/dsh-auto-update) | 240 分钟 | 退出时装 | 自己 detached 拉起 | 和 KeepAlive 抢 |
| [dsh-update-checker](https://github.com/Airmetro/dsh-update-checker) | 页面加载加 6 小时 | 一键 | 看门狗 `kill -9` 后自己拉起 | 启动器只认 Windows 文件名；和 KeepAlive 抢 |
| [@henlii/dsh-update](https://github.com/henlii/dsh-plugins) | 手动 | 一键 | `systemctl --user` 或 `setsid` | 不认 launchd |
| [dsh-update-status](https://github.com/idoall/dsh-update-status) | 只显示 | 不装 | launchd 受监督重启 | 只能补重启 |
| [dsh-daemon](https://github.com/chenkai2/dsh-daemon) | 自更新 | 不更新本体 | launchd 看门狗 | 同上 |

值得抄的两点已经做进去了：装完校验整棵树（`tree_ok`），npm 残留目录拒绝安装。没抄的和原因在 [TODO.md](TODO.md)。

## 已知边界

- 安装是原地 `npm i -g`。装到一半被打断时，运行中的树会被 npm 删掉一部分；之后每次运行都拒绝再装，要人工清理那个 `.dsh-*` 目录。
- 健康检查只到「端口由新进程应答 401 或 200」。新版能启动但插件坏掉，不会回滚。
- 回滚靠 npm 缓存或 registry，两者都不可用时服务会停。
- 成功和推迟没有通知，状态看 `status`。
- 只管 `dsh web`。

## 验证

`./drill.sh` 在临时目录里装真实的 dsh 版本、起一个真实的 `dsh web`（`DSH_HOME` 隔离，端口 34567），跑 8 个阶段。`QUICK=1 ./drill.sh` 只跑不需要额外安装的阶段，约 90 秒，用来改的时候快速反馈。

| 阶段 | 断言 |
| --- | --- |
| semver | 10 组用例，含 rc.10 高于 rc.9、alpha 不被 latest 降级 |
| 空闲检查 | 会话刚被写过就推迟，`status` 说 update pending |
| 起不来的版本 | 回滚到旧版、钉住版本和原因、`status` 说 pinned、服务真实可用 |
| 被钉住的版本 | 不重试 |
| npm 残留目录 | 拒绝安装 |
| 整树校验 | 缺资源、缺 `index.html`、版本不符都判失败 |
| `--force` | 升级、重启、pid 变化、旧钉子清掉 |
| 手动运行 | 不带环境变量也能从配置文件找到服务 |

已跑通的环境：macOS 26.5.1（arm64）、node v26.7.0、npm 11.19.0、dsh 0.2.2-rc.4 升 0.2.2-rc.5。全量 drill 约 5 分钟；临时目录里是 dsh 的一个完整解包，约 1.4 GB，结束后删除（`KEEP=1` 保留）。

## 目录

```
dsh-update.sh                      更新器（run / status）
launchd/dsh-update.plist.template  job 的 plist 模板
drill.sh                           端到端验证
```

## 许可证

MIT
