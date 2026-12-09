# dsh-auto-update

让 macOS 上的 DeepSeek Harness（`@deepseek-ai/dsh`）自己跟住 npm 的 `latest`。launchd 每小时跑一个小二进制：有更新就装，装完重启 `dsh web`；只在没有会话在跑时动手，新版起不来就装回上一版并告诉你。

不用 sudo，不往 dsh 里装插件。一个 Rust 二进制（约 450 KB），依赖只有系统自带的 launchctl、lsof，和 dsh 本身要的 node、npm。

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
git clone https://github.com/ttxs69/dsh-auto-update.git
cd dsh-auto-update
./install.sh
```

`install.sh` 只需要知道一件事：dsh web 是以哪个 launchd label 在跑。它会自己在 `~/Library/LaunchAgents` 里找运行 dsh 的那个，找到就打印 `using <label>`；找不到或有多个，会让你用 `DSH_UPDATE_LABEL=<label> ./install.sh` 指定。然后它从最新的 GitHub Release 下载本机架构的二进制（约 450 KB），对照 `SHA256SUMS` 校验，校验不过就改用 cargo 从源码编译；再找 node、npm 和 npm 前缀，渲染 plist，加载 job，当场跑一次检查，最后打印 `status`。再跑一次就是重装。

为什么要校验：这个二进制以你的身份跑 `npm i -g` 和 `launchctl`，所以下载来的文件必须和 Release 里附带的 `SHA256SUMS` 一致才会被执行；不一致就当没下载过，退回源码编译。想跳过下载只信自己的工具链，用 `DSH_UPDATE_FROM_SOURCE=1 ./install.sh`。

它做了什么假设：dsh web 已经作为 LaunchAgent 在跑（没有的话 job 每次都会跳过，`install.sh` 也会警告）；node 在 PATH 上且和 npm 的前缀一致；没有 cargo 时，Release 里有本机架构的二进制（现在只有 arm64，因为只有这台机器验证过；Intel 会自动退回源码编译）。

卸载：

```sh
launchctl bootout gui/$(id -u)/com.example.dsh-update
rm ~/Library/LaunchAgents/com.example.dsh-update.plist
```

`~/.dsh/update/env` 是给手动运行用的：launchd 的 job 和你手敲的命令读同一份机器设置，所以 `status` 不用带环境变量。端口不是 3080、前缀不是 npm 默认的，在同一个文件里加 `DSH_UPDATE_PORT=` 或 `DSH_UPDATE_PREFIX=`。

## 日常

```sh
~/.dsh/bin/dsh-update status          # 一眼看出状态
~/.dsh/bin/dsh-update run             # 立刻跑一次
~/.dsh/bin/dsh-update run --force     # 忽略空闲检查
```

`status` 的输出：

```
installed    0.2.2-rc.5
latest       0.2.2-rc.6
state        update pending: 0.2.2-rc.5 -> 0.2.2-rc.6, waiting for 120 quiet minutes (or: dsh-update run --force)
previous     0.2.2-rc.4 (1.3G, removed on the next run)
pinned       0.2.2-rc.6 the service did not answer after restart (2026-12-08 03:12)
last change  2026-12-08 03:12 OK: 0.2.2-rc.6 is live on :3080
service      com.example.dsh-web: running
log          /Users/you/.dsh/logs/update.log
```

`state` 一行是结论，后面跟着能做的事：pinned 时告诉你删哪个文件可以重试；等空闲时告诉你 `--force` 可以不等；registry 读不到时告诉你下一次会重试。`previous` 是换下来的那棵树，带体积，新版确认能应答之后的下一轮运行会把它删掉。`last change` 是日志里最后一条不是例行「up to date」的行。

回滚和「服务没起来」会发一条 macOS 通知；成功和推迟不发。

## 为什么是 Rust，不是 shell

第一版是 300 行 POSIX sh，能用，但每一种「脆弱」都踩到了：退出码是隐式全局，一个 `rm` 覆盖了前一行 `apply` 的 `$?`，让 CRITICAL 分支永远走不到；macOS 的 `ps` 没有 `etimes`，改用 `lstart` 再用 `date -j` 换算；返回码 0/1/2 编码三种结果，三处调用方各自解码；sh 没有局部变量，读者要扫全部函数才知道什么能改一个变量。Rust 里这些分别是 `Result`、一个 crate、一个 enum、真正的 `let`。

代价：sh 版任何人 `cat` 一遍就能审计；二进制要信任构建产物。`install.sh` 默认下载 Release 里的二进制，用 `SHA256SUMS` 保证它和 CI 从 `dsh-update-rs/src/main.rs` 编出来的一致；想只信自己机器上的工具链，`DSH_UPDATE_FROM_SOURCE=1` 从源码编。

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

已经做进去的三点：装完校验整棵树、暂存后换目录（照 @henlii/dsh-update 的 `stagedNpmInstall` 和 `swapStagedTree`）、不碰运行中的树。没抄的和原因在 [TODO.md](TODO.md)。

## 已知边界

- 健康检查只到「端口由新进程应答 401 或 200」。新版能启动但插件坏掉，不会回滚。
- 暂存和旧树要占双份磁盘：dsh 解包后约 1.3 GB，换目录之后旧树留到新版被确认，也是 1.3 GB。
- 成功和推迟没有通知，状态看 `status`。
- 只管 `dsh web`，只管 macOS。

## 验证

`./drill.sh` 在临时目录里装真实的 dsh 版本、起一个真实的 `dsh web`（`DSH_HOME` 隔离，端口 34567），跑 12 个阶段。`QUICK=1 ./drill.sh` 只跑不需要额外安装的阶段，约 2 分钟。`UPDATER=<path>` 指定要测的可执行文件，默认是 `dsh-update.sh`；测二进制用 `UPDATER=$PWD/dsh-update-rs/target/release/dsh-update ./drill.sh`。两个版本跑的是同一套 72 条断言。

一次只能跑一个 drill：它们共用端口 34567 和同一个 launchd label。上一次 drill 被杀（`Ctrl-C`、`job kill`）时 launchd 里的服务可能还活着，下一次会在启动时因为端口被占而拒绝；按它打印的 pid 清掉再跑。不要并行跑两个版本来省时间。

断言的都是用户能看见的东西：磁盘上的树是哪个版本、launchd 里的 pid 变没变、`status` 打印什么、退出码、`journal` 和 `pinned` 文件的内容。不直接调内部函数，不比日志整句（只比关键词），期望值从需求手写，不用被测代码算出来。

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

已跑通的环境：macOS 26.5.1（arm64）、rustc 1.100.1、node v26.7.0、npm 11.19.0、dsh 0.2.2-rc.4 升 0.2.2-rc.5。全量 drill 约 10 分钟；临时目录最多两份 dsh 解包，约 3 GB，结束后删除（`KEEP=1` 保留）。

## 持续集成

`.github/workflows/ci.yml` 有两个 job：

| job | 什么时候跑 | 在哪 | 做什么 |
| --- | --- | --- | --- |
| `build` | 每次 push 和 PR | ubuntu | 按 `rust-toolchain.toml` 装钉死的 rustc（`1.100.1`，带 rustfmt 和 clippy），`cargo build`、`clippy -D warnings`、`fmt --check` 都 `--locked`；`sh -n` 四个脚本；跑二进制的两个只读探针 |
| `drill` | PR 和手动（`gh workflow run ci.yml`） | `macos-15` | 起 `drill.sh`，真 launchd、真 dsh web，约十分钟 |

`build` 是每次 push 的门；`drill` 不在每次 push 上跑，因为它一次要装 3 GB、跑十分钟。本地改了 `main.rs` 之后自己跑 `UPDATER=… ./drill.sh`，别等 CI。

两个坑，都踩过：

- 不要在工作流里 `curl … | sh` 装 rustup。安装脚本会 `exec` 掉那一步的 shell，后面的 `GITHUB_PATH` 那行根本没跑，job 却显示 success，因为它用的是镜像里本来就有的 cargo。runner 自带 rustup，`rust-toolchain.toml` 让 `cargo` 第一次跑时装精确的那一版，本地和 CI 不可能漂。
- `macos-latest` 在托管 runner 上排不上队：第一次 dispatch 十五分钟后被取消，注解是「The job was not acquired by Runner of type hosted even after multiple attempts」，GitHub 自己说是 arm64 容量问题。`macos-15` 第一次就排上了。

## 目录

```
install.sh                         一条命令装好，只需要 dsh web 的 launchd label
dsh-update-rs/src/main.rs          更新器（run / status，另有两个只读探针供 drill 用）
launchd/dsh-update.plist.template  job 的 plist 模板
drill.sh                           端到端验证，同一套断言测 sh 和二进制
drill/service.sh                   drill 用：drill 服务的 wrapper，能拒绝启动指定版本来模拟起不来
dsh-update.sh                      第一版（POSIX sh），已停用，保留一个版本周期供对照
```

## 许可证

MIT
