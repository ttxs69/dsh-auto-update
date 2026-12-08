# dsh-auto-update

让 macOS 上的 DeepSeek Harness（`@deepseek-ai/dsh`）自己跟住 npm 的 `latest`。launchd 每小时跑一个 sh 脚本：有更新就装，装完重启 `dsh web`；只在没有会话在跑时动手，新版起不来就装回上一版并告诉你。

不用 sudo，不往 dsh 里装插件。依赖只有系统自带的 sh、launchctl、curl、lsof，和 dsh 本身要的 node、npm。

## 一次运行做什么

1. 服务没在跑就退出。
2. 读 npm 的 `latest`；不比本地新就退出。按 semver 比，不会把更高的 alpha 降回 rc。
3. 这个版本上次没起来过（被钉住）就退出。
4. `$DSH_HOME/sessions` 下任何文件 120 分钟内被写过就退出。`--force` 跳过这一条。
5. 新版装到旁边的暂存目录，校验版本和 Web 前端（`index.html` 和它引用的本地资源），再用两次 rename 换进去。正在运行的树全程不被碰。
6. `launchctl kickstart -k` 重启；端口要由一个不是重启前的进程应答 401 或 200。
7. 不应答就把换下来的旧树换回去再重启，把坏版本连同原因钉住，并发一条通知。回滚不碰网络。

## 上一次没跑完怎么办

每一步都从磁盘上现在的状态出发，不依赖上一次「打算做什么」。每次运行开头先对账：

| 上一次停在哪 | 这一次看到什么 | 做什么 |
| --- | --- | --- |
| 暂存装到一半 | 暂存目录不完整 | 删掉，当作没发生过 |
| 第一次 rename 之后 | 运行目录不完整，旁边的旧树完整 | 把旧树挪回去 |
| 换目录之后、重启之前 | 日志里有记录；旧进程还在应答 | 把换目录撤销，旧树挪回去，服务不动 |
| 重启之后、新版没应答 | 日志里有记录；没人在应答 | 补做重启和探测，不应答就回滚 |
| 任何一步之后被杀 | 锁里的 pid 已经不在，或者那个 pid 比锁还老（pid 被复用） | 当作陈旧锁，清掉 |

记录（`journal`）和钉住的版本都是先写临时文件再 rename，不会被读到半截。测试覆盖了上表每一行（`drill.sh` 阶段 7 到 10）。

旧树留到新版被确认为止：记录只在新版应答后才删，所以「记录不在、旧树还在」说明上一轮已经确认，这一轮开头把旧树删掉（阶段 6b）。在那之前它是回滚的来源，回滚不碰网络。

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
previous     0.2.2-rc.4
pinned       0.2.2-rc.6 the service did not answer after restart (2026-12-08 03:12)
last change  2026-12-08 03:12 OK: 0.2.2-rc.6 is live on :3080
service      com.example.dsh-web: running
log          /Users/you/.dsh/logs/update.log
```

`state` 一行就是结论：up to date、update pending（还差什么）、pinned、registry unreadable、上一次被打断、另一个运行在进行。`previous` 是换下来的那棵树，下次回滚会用它；新版确认能应答之后的下一轮运行会把它删掉。`last change` 是日志里最后一条不是例行「up to date」的行。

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
| [@henlii/dsh-update](https://github.com/henlii/dsh-plugins) | 手动 | 一键，暂存后换目录 | `systemctl --user` 或 `setsid` | 不认 launchd |
| [dsh-update-status](https://github.com/idoall/dsh-update-status) | 只显示 | 不装 | launchd 受监督重启 | 只能补重启 |
| [dsh-daemon](https://github.com/chenkai2/dsh-daemon) | 自更新 | 不更新本体 | launchd 看门狗 | 同上 |

已经做进去的三点：装完校验整棵树（`tree_complete`）、暂存后换目录（照 @henlii/dsh-update 的 `stagedNpmInstall` 和 `swapStagedTree`）、不碰运行中的树。没抄的和原因在 [TODO.md](TODO.md)。

## 已知边界

- 健康检查只到「端口由新进程应答 401 或 200」。新版能启动但插件坏掉，不会回滚。
- 暂存和旧树要占双份磁盘：dsh 解包后约 1.3 GB，换目录之后旧树留到新版被确认，也是 1.3 GB。
- 成功和推迟没有通知，状态看 `status`。
- 只管 `dsh web`。

## 验证

`./drill.sh` 在临时目录里装真实的 dsh 版本、起一个真实的 `dsh web`（`DSH_HOME` 隔离，端口 34567），跑 12 个阶段。`QUICK=1 ./drill.sh` 只跑不需要额外安装的阶段，约 2 分钟，用来改的时候快速反馈。

| 阶段 | 断言 |
| --- | --- |
| semver | 10 组用例，含 rc.10 高于 rc.9、alpha 不被 latest 降级 |
| 空闲检查 | 会话刚被写过就推迟，`status` 说 update pending |
| 起不来的版本 | 回滚到旧版、钉住版本和原因、`status` 说 pinned、服务真实可用 |
| 被钉住的版本 | 不重试 |
| 整树校验 | 缺资源、缺 `index.html`、版本不符都判失败 |
| `--force` | 升级、重启、pid 变化、旧树留作回滚、旧钉子和日志记录清掉 |
| 确认后的下一轮 | 旧树删掉，服务 pid 不变 |
| 换目录后、重启前被杀 | 撤销换目录，服务 pid 不变 |
| 重启后、新版没应答被杀 | 回滚并钉住 |
| 换目录到一半被杀 | 旧树挪回去，暂存删掉 |
| 陈旧锁；跑两遍 | 陈旧锁被清掉；第二遍什么都不做 |
| 手动运行 | 不带环境变量也能从配置文件找到服务 |

已跑通的环境：macOS 26.5.1（arm64）、node v26.7.0、npm 11.19.0、dsh 0.2.2-rc.4 升 0.2.2-rc.5。全量 drill 约 7 分钟；临时目录最多两份 dsh 解包，约 3 GB，结束后删除（`KEEP=1` 保留）。

## 目录

```
dsh-update.sh                      更新器（run / status）
launchd/dsh-update.plist.template  job 的 plist 模板
drill.sh                           端到端验证
drill/service.sh                   drill 用：drill 服务的 wrapper，能拒绝启动指定版本来模拟起不来
```

## 许可证

MIT
