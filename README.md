# dsh-auto-update

让 DeepSeek Harness（`@deepseek-ai/dsh`）自己跟住 npm 的 `latest`：macOS 上由 launchd、Linux 上由 systemd user timer 每小时跑一个小二进制，有更新就装，装完重启 `dsh web`；只在没有会话在跑时动手，新版起不来就装回上一版并告诉你。

不用 sudo，不往 dsh 里装插件。一个 Rust 二进制（约 450 KB），依赖只有系统自带的 launchctl、lsof（macOS）或 systemctl、lsof 或 ss（Linux），和 dsh 本身要的 node、npm。

## 一次运行做什么

1. 服务没在跑就退出。
2. 读 npm 的 `latest`；不比本地新就退出。按 semver 比，不会把更高的 alpha 降回 rc。
3. 这个版本上次没起来过（被钉住）就退出。
4. `$DSH_HOME/sessions` 下任何文件 120 分钟内被写过就退出。`--force` 跳过这一条。
5. 新版装到旁边的暂存目录，校验版本和 Web 前端（`index.html` 和它引用的本地资源），再用两次 rename 换进去。正在运行的树全程不被碰。
6. 重启服务（`launchctl kickstart -k`，Linux 上 `systemctl --user restart`）；端口要由一个不是重启前的进程应答 401 或 200。
7. 不应答就把换下来的旧树换回去再重启，把坏版本连同原因钉住，并发一条通知。回滚不碰网络。

## 上一次没跑完怎么办

每一步都从磁盘上现在的状态出发，不依赖上一次「打算做什么」。每次运行开头先对账：看运行目录里的版本、有没有记录文件、端口是谁在应答，就能推断上一次停在哪，然后补完或撤销。被杀在任何一点都收得住。那张「磁盘上看到什么、推断停在哪、做什么」的表在 [ARCHITECTURE.md](ARCHITECTURE.md)「原理一：对账」。

## 安装

```sh
git clone https://github.com/ttxs69/dsh-auto-update.git
cd dsh-auto-update
./install.sh
```

`install.sh` 只需要知道一件事：dsh web 是以哪个 launchd label（macOS）或哪个 systemd --user 单元（Linux）在跑。它会自己找运行 dsh 的那个，找到就打印 `using <label>`；找不到或有多个，会让你用 `DSH_UPDATE_LABEL=<label> ./install.sh` 指定。然后它从最新的 GitHub Release 下载本机架构的二进制（约 450 KB），对照 `SHA256SUMS` 校验，校验不过就改用 cargo 从源码编译；再找 node、npm 和 npm 前缀，渲染 job（plist，或 `dsh-update.service` 加 `dsh-update.timer`），加载它，当场跑一次检查，最后打印 `status`。再跑一次就是重装。

为什么要校验：这个二进制以你的身份跑 `npm i -g` 和 `launchctl`（Linux 上是 `systemctl --user`），所以下载来的文件必须和 Release 里附带的 `SHA256SUMS` 一致才会被执行；不一致就当没下载过，退回源码编译。想跳过下载只信自己的工具链，用 `DSH_UPDATE_FROM_SOURCE=1 ./install.sh`。

连不上 GitHub 时：`DSH_UPDATE_DOWNLOAD_BASE=<url> ./install.sh` 让它从别的根下载同名文件（rustup 的 `RUSTUP_UPDATE_ROOT`、Homebrew 的 `HOMEBREW_BOTTLE_DOMAIN` 是同一个做法）。要知道的一点：`SHA256SUMS` 和二进制来自同一个根，所以校验和挡的是传输损坏，挡不住一个提供假文件的镜像。退回源码编译那条路不依赖 registry：依赖连源码放在 `dsh-update-rs/vendor/`，编译带 `--offline`，只有 rustup 第一次装钉死的工具链时需要联网。

它做了什么假设：dsh web 已经作为 LaunchAgent（macOS）或 systemd --user 单元（Linux）在跑，没有的话 job 每次都会跳过，`install.sh` 也会警告；node 在 PATH 上，macOS 上还要和 npm 的前缀一致；Linux 上 npm 全局前缀必须是你自己的（更新器以你的身份跑 `npm i -g`，不用 sudo，前缀归 root 就每次都失败，`install.sh` 会直接拒绝）；没有 cargo 时 Release 里要有本机架构的二进制：v0.2.0 起有 macOS 的 `dsh-update-arm64`，和 Linux 的 `dsh-update-linux-x86_64`、`dsh-update-linux-aarch64`（v0.2.0 的 Linux 二进制在 Ubuntu 22.04 上构建，要 glibc 2.35 及以上；之后的版本是静态链接的 musl 二进制，不依赖系统的 glibc）；其它情况自动退回源码编译。

Linux 上多两件事：`dsh-update.timer` 要在没有登录会话时也走，需要 linger（`loginctl enable-linger`），`install.sh` 会开，开不了会警告；通知走 `notify-send`，服务器上没有桌面，通常没人收到，回滚和失败只留在日志和 `status` 里。

首装那一次检查在 Linux 上是通过单元跑的（`systemctl --user start dsh-update.service`）：timer 是 `OnBootSec=1min`，开机已久的机器上它一启用就触发，`install.sh` 若自己再调一次二进制，只会和它抢锁，第一屏就成了「another run is in progress」。

卸载：

```sh
# macOS
launchctl bootout gui/$(id -u)/com.example.dsh-update
rm ~/Library/LaunchAgents/com.example.dsh-update.plist

# Linux
systemctl --user disable --now dsh-update.timer
rm ~/.config/systemd/user/dsh-update.service ~/.config/systemd/user/dsh-update.timer
systemctl --user daemon-reload
```

`~/.dsh/update/env` 是给手动运行用的：定时 job 和你手敲的命令读同一份机器设置，所以 `status` 不用带环境变量。端口不是 3080、前缀不是 npm 默认的，在同一个文件里加 `DSH_UPDATE_PORT=` 或 `DSH_UPDATE_PREFIX=`。Linux 上 `install.sh` 还会写 `DSH_UPDATE_NODE_DIR=`：node 和 npm 不在 npm 前缀的 `bin` 里，而 npm 的 shebang 是 `#!/usr/bin/env node`，手动运行时 PATH 里排第一的 node 未必是它。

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

回滚和「服务没起来」会发一条通知（macOS 走通知中心，Linux 走 `notify-send`）；成功和推迟不发。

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
- 只管 `dsh web`；只管 macOS（launchd）和 Linux（systemd --user）。
- Linux 上重启后新版要在 60 秒内应答。两台 2 核 Ubuntu 上实测冷启动 31 秒、热启动 12 到 19 秒，余量大约两倍；更慢的机器会被判成「没起来」而回滚并钉住，删掉 `~/.dsh/update/pinned` 重试即可。
- 更新本身要内存：npm 装这棵树要 1.2 到 1.9 GB 内存（冷缓存在 3 GB 上限的容器里能装完；按进程 RSS 采样峰值到过 1.9 GB，其中含可回收的文件页；被 OOM 杀时匿名页 1.5 到 1.7 GB），dsh web 同时占 0.3 到 0.5 GB。可用内存不到 2 GB、swap 又小的机器（比如 1.7 GB 内存加 1 GB swap 的 VPS）不会走到「回滚」，而是被 npm 拖到整机卡死；更新器不碰正在运行的树，但挡不住 npm 把内存吃光。被 OOM killer 打断时日志会写「npm was killed by signal 9」；更新器目前不检查可用内存，见 [TODO.md](TODO.md)。

## 验证

`./drill.sh` 在临时目录里装真实的 dsh 版本、起一个真实的 `dsh web`（`DSH_HOME` 隔离，端口 34567，launchd 或 systemd --user），跑 13 个阶段。`QUICK=1 ./drill.sh` 只跑不需要额外安装的阶段，约 2 分钟。`UPDATER=<path>` 指定要测的可执行文件，默认是 `dsh-update.sh`；测二进制用 `UPDATER=$PWD/dsh-update-rs/target/release/dsh-update ./drill.sh`。sh 版和二进制跑的是同一套断言，二进制现在 82 条。

一次只能跑一个 drill：它们共用端口 34567 和同一个 launchd label（Linux 上是同一个 user 单元）。上一次 drill 被杀（`Ctrl-C`、`job kill`）时 launchd 里的服务可能还活着，下一次会在启动时因为端口被占而拒绝；按它打印的 pid 清掉再跑。不要并行跑两个版本来省时间。

断言的都是用户能看见的东西：磁盘上的树是哪个版本、launchd 或 systemd 里的 pid 变没变、`status` 打印什么、退出码、`journal` 和 `pinned` 文件的内容。不直接调内部函数，不比日志整句（只比关键词），期望值从需求手写，不用被测代码算出来。

| 阶段 | 断言 |
| --- | --- |
| semver | 10 组用例，含 rc.10 高于 rc.9、alpha 不被 latest 降级 |
| 空闲检查 | 会话刚被写过就推迟，`status` 说 update pending |
| npm 装到一半被杀 | 退出码 1，日志点名杀死 npm 的信号，树、服务 pid、`journal`、`pinned` 都不变 |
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

全量 drill 在 macOS 上约 10 分钟，Linux 虚拟机里约 11 分钟；临时目录最多两份 dsh 解包，约 3 GB，结束后删除（`KEEP=1` 保留沙箱）。

已跑通的环境（2026-12-09，二进制，82 条）：macOS 26.5.1（arm64）、rustc 1.100.1、node v26.7.0、npm 11.19.0；Ubuntu 24.04.5（arm64，OrbStack 虚拟机，systemd 255）、rustc 1.100.1、node v24.24.0、npm 11.21.3。两个平台都是 dsh 0.2.2-rc.4 升 0.2.2-rc.5。Linux 上另外实跑过一遍 `install.sh`（自己找到 `dsh-web.service`，没有 Release 二进制时退回源码编译），和一次真实的 rc.4 升 rc.5（由 timer 的单元触发，21 秒）。没验证的：x86_64 的 Linux 上更新器没跑过 drill；代码没有架构分支，但两台 x86_64 真机的内存都不够，见「已知边界」。

没有 Linux 机器时怎么跑 Linux 的 drill：用 OrbStack 起一台虚拟机（`orbctl create -u drill ubuntu:24.04 dsh-drill`），装 `build-essential lsof curl xz-utils`；Node 用官方 tarball（对照 `SHASUMS256.txt` 校验）解到 `~/.local/node`；rustup 用 `--default-toolchain none` 装，版本由 `rust-toolchain.toml` 挑；`loginctl enable-linger`；把仓库拷进去，`PATH` 里带上 node 和 `~/.cargo/bin` 再跑 `drill.sh`。四个坑：Docker 容器不行，OrbStack 给容器的 cgroup 是只读的，用户管理器起不来；`/tmp` 在这些虚拟机里是 tmpfs，drill 的沙箱（两棵 1.2 GB 的树）算内存，机器要给到 4 GB 以上；cargo 自带的 HTTP 客户端在有些网络下拉不动 crates.io（同一台机器上 curl 是通的），换镜像后把依赖的 `.crate` 放进 `~/.cargo/registry/cache` 用 `--offline` 编；npm 缓存是冷的时候，每个阶段都要等一次完整的 669 包下载，冷缓存下别给单次调用设十分钟的超时。

## 持续集成

`.github/workflows/ci.yml` 有三个 job：

| job | 什么时候跑 | 在哪 | 做什么 |
| --- | --- | --- | --- |
| `build` | 每次 push 和 PR | ubuntu | 按 `rust-toolchain.toml` 装钉死的 rustc（`1.100.1`，带 rustfmt 和 clippy），`cargo build`、`clippy -D warnings`、`fmt --check`、`test` 都 `--locked`；`sh -n` 四个脚本；跑二进制的两个只读探针 |
| `musl` | 每次 push 和 PR | ubuntu 的 x86_64 和 arm64 | 在官方 alpine 镜像里构建发版要发的两个 musl 二进制，验证它是静态的、能在 runner 的 glibc 系统上跑 |
| `drill` | PR 和手动（`gh workflow run ci.yml`） | `macos-15` | 起 `drill.sh`，真 launchd、真 dsh web，约十分钟 |

`build` 和 `musl` 是每次 push 的门；`drill` 不在每次 push 上跑，因为它一次要装 3 GB、跑十分钟。本地改了 `main.rs` 之后自己跑 `UPDATER=… ./drill.sh`，别等 CI。Linux 的 drill 不在 CI 里：托管 ubuntu runner 上有没有可用的 user manager 没有验证过，只在 macOS 上的 OrbStack 虚拟机或真机上跑。

两个坑，都踩过：

- 不要在工作流里 `curl … | sh` 装 rustup。安装脚本会 `exec` 掉那一步的 shell，后面的 `GITHUB_PATH` 那行根本没跑，job 却显示 success，因为它用的是镜像里本来就有的 cargo。runner 自带 rustup，`rust-toolchain.toml` 让 `cargo` 第一次跑时装精确的那一版，本地和 CI 不可能漂。
- `macos-latest` 在托管 runner 上排不上队：第一次 dispatch 十五分钟后被取消，注解是「The job was not acquired by Runner of type hosted even after multiple attempts」，GitHub 自己说是 arm64 容量问题。`macos-15` 第一次就排上了。

## 发版

打 `v*` tag 触发 `.github/workflows/release.yml`：ubuntu 上先建 Release 对象，然后 macOS arm64 和 Linux 的 x86_64、aarch64 三个构建各自上传，最后写一份 `SHA256SUMS`。Linux 的两个是在官方 `rust:<版本>-alpine` 镜像里构建的静态 musl 二进制（镜像版本从 `rust-toolchain.toml` 读，两者不会漂），不依赖系统的 glibc，所以用哪个 runner 镜像都行；上传前在 runner 自己的 glibc 系统上验证它是静态的、能跑。ripgrep、bat、ruff、uv 发的 Linux 版也都是 musl。

macOS 的 runner 有时排很久，GitHub 会在十五分钟后取消还在排队的 job。三个构建互相独立，Linux 的产物不受它影响；缺的那个用 `gh run rerun --failed` 补。如果 tag 自己那次运行已经救不回来（比如工作流本身有错），修好 `main` 之后用 `gh workflow run release.yml --ref main -f tag=vX.Y.Z` 重建那个 tag，tag 本身不动。

## 目录

```
ARCHITECTURE.md                    它怎么工作、为什么这样设计（改代码之前读）
install.sh                         一条命令装好，只需要知道 dsh web 的 launchd label（macOS）或 user 单元（Linux）
dsh-update-rs/src/main.rs          更新器（run / status，另有两个只读探针供 drill 用）
launchd/dsh-update.plist.template  job 的 plist 模板
systemd/dsh-update.service         Linux 的 oneshot 单元（install.sh 渲染）
systemd/dsh-update.timer           Linux 的每小时 timer
drill.sh                           端到端验证，同一套断言测 sh 和二进制
drill/service.sh                   drill 用：drill 服务的 wrapper，能拒绝启动指定版本来模拟起不来
dsh-update.sh                      第一版（POSIX sh），已停用，保留一个版本周期供对照
```

## 许可证

MIT
