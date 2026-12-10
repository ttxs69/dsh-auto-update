# EVENTS

带日期的事件日志：发布、故障、外部事件、关键决策。只追加，不改写。

## 2026-12-10

- **发布 · v0.2.1**。run 48470487468 一次全过，包括 macOS（这次排到了 runner）。Linux 的两个二进制第一次是 musl。核对时又撞上「本机直连 GitHub 下载不通」：`gh release download` 七分钟只下了一半，带超时重试四次都失败；换到 tencent 上用 `curl` 一次成功。这本身就是第 3 个问题的现场证据，也是 `DSH_UPDATE_DOWNLOAD_BASE` 存在的理由。
- **调研 · 发版的四个问题别人怎么做**。A runner 排队：读了 ripgrep、bat、ruff、uv、rolldown、cargo-binstall、rustup 的工作流，没有一个让构建 job 互等，都是每个目标一个 job、`fail-fast: false`，产物交给单独的发布 job 或各自上传到先建好的 Release；本仓库昨晚改成的结构就是 ripgrep 的结构，不再动。B glibc：ripgrep、bat、ruff、uv 都发 musl 静态版，ripgrep 的 Linux 目标清一色是 musl。C GitHub 下载不通：rustup 的 `RUSTUP_UPDATE_ROOT`、Homebrew 的 `HOMEBREW_BOTTLE_DOMAIN`、Go 的 `GOPROXY` 是同一个模式，一个环境变量覆盖下载根。D 经 npm 分发：esbuild、rollup、biome、oxide、lightningcss 都是主包加 `optionalDependencies` 平台包（`os`、`cpu`，分 glibc 和 musl 的还有 `libc`），npmmirror 上版本和官方一致；暂不做，等 GitHub 下载对真实用户确实不可用再说。E crates.io：Cargo 文档给了 `replace-with`、`cargo vendor`、`--offline`。调研笔记没有进仓库，结论都在本条和下面三条里。
- **决策 · Linux 发静态 musl 二进制**。二进制动态链接 glibc 时，构建镜像的 glibc 决定了哪些发行版能跑（v0.2.0 因此只能用 ubuntu-22.04 的 runner）。改在官方 `rust:<版本>-alpine` 镜像里构建：这个 crate 没有一行 C 代码，musl 的那些已知差异（DNS 解析、dlopen）碰不到。实测：arm64 8 秒、x86_64（Rosetta）15 秒编完；`GLIBC_` 符号引用 0 个；aarch64 的在 Ubuntu 22.04 上、x86_64 的在 Ubuntu 24.04（tencent，带着它真实的配置跑 `status` 读到在跑的服务）都通过。体积从 439 KB 和 479 KB 变成 594 KB 和 607 KB。`RUSTUP_TOOLCHAIN` 从 `rust-toolchain.toml` 读出来传进容器，镜像里已有的工具链被直接使用，不再联网装 rustfmt 和 clippy。CI 加 `musl` job，每次 push 在两个架构的 runner 上构建并验证，发版不再是第一次知道它坏掉的地方。
- **决策 · 依赖 vendor 进仓库，源码回退离线编译**。`cargo vendor` 之后 `semver` 一个包 188 KB、25 个文件；`dsh-update-rs/.cargo/config.toml` 把 crates-io 换成这份本地副本，Cargo.lock 不变。验证方式是给 cargo 一个空的 `CARGO_HOME` 加 `--offline`，编过，clippy 和测试也过。`install.sh` 的 `build_from_source` 改成 `--locked --offline`：下载失败往往正是因为网络不通，回退那一步再去拉 crates.io 等于没回退。
- **决策 · 下载根可以用 `DSH_UPDATE_DOWNLOAD_BASE` 覆盖**。默认 github.com。验证时把 `download_release` 抽出来对着本地 HTTP 服务跑（测试副本只去掉了 `--proto '=https'`）：设了变量就从那里下载并校验通过；校验和被篡改时拒绝；地址指到没人服务的端口时返回 1，没有悄悄退回 GitHub。macOS 和 Linux 各验一遍。写进 README 的一句：校验和和二进制同源，挡损坏，不挡恶意镜像。
- **踩坑 · 重定向写出的二进制没有可执行位**。CI 的 `musl` job 第一次在真 runner 上跑（run 48452963508）：alpine 镜像里构建成功，验证步骤执行 `dist/dsh-update-linux-…` 时报 `Permission denied`（退出码 126）。本地验证那一步是手工 `chmod 700` 之后才跑的，工作流里漏了这一行。构建步骤之后补 `chmod 700 dist/dsh-update-linux-*`，run 48453291777 两个架构全过。
- **踩坑 · `file` 对 x86_64 的 musl 二进制说的是 `static-pie linked`**，不是 `statically linked`（aarch64 才是）。工作流里「验证是静态的」那一步按本地 arm64 的输出写成 `grep "statically linked"`，到 x86_64 上会失败；本地把两个架构都编了一遍才发现，改成两种都认。
- **踩坑 · v0.2.0 的发版两次被 macOS arm64 队列取消**。tag 触发的 run 48353896497 里，`macos` job 排了十五分钟被 GitHub 取消，注解是「The job was not acquired by Runner of type hosted even after multiple attempts」和「Due to capacity constraints, jobs targeting macOS arm64 runners may experience longer queue times」；`gh run rerun --failed` 一次，同样结果。旧结构里 Linux 的两个构建 `needs: macos`（它们只需要 Release 对象存在），于是跟着跳过，一个产物都没有。改法：ubuntu 上的 `create` job 先建 Release，`macos` 和 `linux` 各自只依赖它；`sums` 用 `if: always()`，给实际上传成功的产物写校验和。第三次（手动触发的 run 48361958074）macOS 排到了 runner，四个产物齐全。
- **踩坑 · `|| true` 吞掉了 create 的真实失败**。第一次手动重建（run 48360928624）两个 Linux job 都报「release not found」，而 `create` job 显示成功：它没有 checkout，`gh release create` 要跑 git 推断仓库，日志是「failed to run git: fatal: not a git repository (or any of the parent directories): .git」，被继承自旧工作流的 `|| true` 吞了。旧工作流里这一步排在 checkout 之后，所以没暴露。改法：每一处 `gh` 调用都写 `--repo "$GITHUB_REPOSITORY"`；create 改成「已存在就跳过，其余失败照实报错」，并用桩 `gh` 验了存在、缺失、出错三种情况。
- **决策 · 给发版加手动入口**。tag 指向的提交带的是当时的工作流，改不了；又不想强推移动一个已发布的 tag。`workflow_dispatch` 带一个 `tag` 输入，从 `main` 启动、checkout 那个 tag 的代码、上传到它的 Release，tag 不动。
- **实测 · 22.04 上构建的二进制能在 22.04 上跑**。`dsh-update-linux-aarch64` 在 OrbStack 的 Ubuntu 22.04（glibc 2.35）上可执行，最高只依赖 `GLIBC_2.34`，三个只读探针返回值都对；`dsh-update-linux-x86_64` 在 Ubuntu 24.04 上同样。`install.sh` 的 `download_release` 对着本地 HTTP 服务验过（测试副本只改了下载地址和 `--proto` 两处）：macOS arm64、Linux x86_64、Linux aarch64 都下载成功且哈希正确，篡改校验和被拒绝，Intel Mac 没有对应产物时返回 1。另记一条网络现象：从本机直接 `curl` GitHub Releases 的下载时通时断（`gh release download` 正常），不通时 `install.sh` 按设计退回源码编译。
- **决策 · 不做容器化，也不把本机的 dsh web 迁进 Docker 的 Linux**。起因是「希望工具能在 Docker 里跑」，先后按「打包成镜像」和「迁进 OrbStack 的 Linux」理解了两轮，两次都偏了；用户要的只是「支持 Linux」。为此写的一份容器调研笔记已从历史里去掉。留下的事实另记在别处：Docker 容器里 systemd 的用户管理器起不来，所以 Linux 的 drill 不能在容器里跑（README「验证」）；dsh web 在容器里默认只绑回环、`--host 0.0.0.0` 被拒绝。
- **决策 · Linux 的 Release 二进制出两个架构，都在 Ubuntu 22.04 上构建**。此前 `release.yml` 只有 x86_64，arm64 的 Linux（Arm 服务器，和 Docker 桌面版在 Apple 芯片上提供的那个 Linux）跑 `install.sh` 只能退回源码编译，而 cargo 在有些网络里拉不动 crates.io。二进制动态链接 glibc，在 24.04 上构建的可能在 22.04 上跑不起来，所以矩阵是 `ubuntu-22.04` 和 `ubuntu-22.04-arm`，取 GitHub 仍提供的最老的镜像（glibc 2.35）。产物名 `dsh-update-linux-x86_64`、`dsh-update-linux-aarch64`，由 runner 的 `uname -m` 决定，`install.sh` 在目标机上用同样的方法拼出来。

## 2026-12-09

- **更正 · npm 的内存峰值不是「常驻 1.9 GB」**。那个数是虚拟机上按进程 RSS 两秒采样的峰值，RSS 含可回收的文件页。在 3 GB 上限的容器里用 cgroup 的 `memory.peak` 重测：冷缓存安装两次都能完成，峰值 1329 MB 和 1155 MB；热缓存时峰值等于上限 3072 MB，是文件页缓存涨满。加上 4 GiB 上限下被 OOM 杀时 npm 的匿名页 1.5 到 1.7 GB，这一步的不可回收内存在 1.2 到 1.9 GB 之间。结论不变（1.7 GB 加 1 GB swap 的机器不够），数字改成区间。
- **更正 · 下面「Linux 版重开」里的「Linux 的 drill 还没跑」已不成立**。arm64 虚拟机上 82 条全绿，见本日后面的条目。
- **事故 · drill 的新阶段覆盖了运行 drill 的那台机器上的真实 npm**。给「npm 装到一半被杀」加阶段 2b 时，用 `> "$PREFIX/bin/npm"` 写桩，而那个路径是指向真实 npm 的软链接，重定向顺着链接把 `/opt/homebrew/lib/node_modules/npm/bin/npm-cli.js` 覆盖成了桩（74 字节）；桩再 `exec` 自己，成了一个空转的进程。17 分钟后从 Homebrew 缓存的 node bottle 里取回原文件（bottle 的 sha256 和 manifest 一致，取回的文件和 bottle 里的 sha256 相同），并把整个 npm 目录和 bottle 逐文件比对，确认只动了这一个。改法：写桩前先 `rm -f` 掉链接，阶段末尾多一条断言「真实的 npm 回到原位」。教训：往「看起来是文件」的路径写东西之前，先看它是不是链接。
- **踩坑 · ali 被 drill 拖到硬重启**。1.7 GB 内存、1 GB swap、`/tmp` 是 868 MB 的 tmpfs。drill 的沙箱在 `/tmp`，npm 装 dsh 的峰值常驻内存实测 1.9 GB。第一次冷缓存安装从 13:50 起机器不再响应 ssh，系统日志在 14:21 戛然而止，16:35 被硬重启；内核没有留下 OOM 记录，符合「有 swap 但远远不够」的活锁。更新器在这类机器上的边界一样：它不动正在运行的树，但挡不住 npm 把内存吃光。
- **实测 · npm 装 dsh 的内存峰值**。2 秒采样：npm 1.9 GB，dsh web 0.3 到 0.5 GB（arm64 虚拟机）。在 4 GiB 的内存 cgroup 里、dsh web 同时在跑时，暂存安装三次全部被 `CONSTRAINT_MEMCG` 击杀：被杀时 npm 的匿名内存 1.5 到 1.7 GB，另有大头是 drill 沙箱占的 shmem 2.24 GB（`/tmp` 是 tmpfs）；不给上限后一次通过。更新器本身的需求按 2 到 2.5 GB 可用内存算。
- **决策 · npm 被信号杀死时，更新器自己把信号写进日志**。npm 被 SIGKILL 时不留任何输出，日志里只有「the install did not complete」，小内存机器上会每小时重复同一句而无线索。`npm_install` 现在区分三种失败：被信号杀（点名信号，说明多半是内存）、退出非零（写退出码）、起不来（写错误）。状态不变，所以不加对账分支；drill 阶段 2b 用一个会自杀的 npm 桩验证，两个平台都过。
- **证伪 · 用 Docker 容器跑 Linux 的 drill**。OrbStack 的容器里 systemd 能当 PID 1，但用户管理器起不来：cgroup 文件系统只读（`--privileged`、`--cgroupns=host`、rw bind mount 都试过），logind 建不出 `/run/user/<uid>`，日志是「Trying to run as user instance, but $XDG_RUNTIME_DIR is not set」，手动 `systemd --user` 静默退出 1。OrbStack 的 Linux 虚拟机（`orbctl create`）是完整的 systemd，linger 和 `systemctl --user` 都和真机一致。
- **决策 · Linux 首装的检查通过单元跑**。timer 是 `OnBootSec=1min`，开机已久的机器上 `systemctl enable --now` 一执行就触发；`install.sh` 原先紧接着自己调一次二进制，和它抢锁，第一屏是「another run is in progress」（本机 10:30 的安装日志里是同一个竞态）。Linux 分支改成 `systemctl --user start dsh-update.service`，它等已经在跑的那次结束。macOS 分支没改，见 TODO 6。
- **更正 · `--prefer-offline` 并不在用**。三处文档写它「已经在用」，`npm_install` 从来没传过。文档改成实话；要不要加见 TODO 5。
- **踩坑 · cargo 自带的 HTTP 客户端在这个网络下拉不动 crates.io**。虚拟机里 `index.crates.io` 和 `static.crates.io` 都是「0 bytes in 30s」，同一台机器上 curl 一秒返回 200。索引换 tuna 通了，crate 文件还是走 `static.crates.io`；最后把本机 cargo 缓存里的 `semver-1.0.28.crate` 拷进虚拟机，`--offline` 编（校验和和 Cargo.lock 一致）。
- **踩坑 · `tar -h` 和 `ln -sfn`**。把虚拟机的 home 打包带走时用了 `tar -h`，它是「解引用软链接」，Node 里 `bin/npm -> ../lib/node_modules/npm/bin/npm-cli.js` 这类相对链接被存成了普通文件；`~/.local/node` 也成了实体目录，随后的 `ln -sfn 目标 ~/.local/node` 把链接建到了那个目录里面。
- **决策 · Linux 版重开**。2026-12-08 的「不做」给的重开条件是「真的有一台 Linux 机器要装」。两台 Ubuntu 上装好了 dsh web（systemd --user），条件满足。原来的三个理由查完两个不成立：`Tm` 结构体在 glibc 和 musl 的 LP64 上与 macOS 布局相同（9 个 int，随后 long 和指针），代码只读前 9 个 int，而且 Linux 的进程启动时间改用 `ps -o etimes` 之后不再经过它；`lsof` 两台都有。成立的是 `launchctl` 和 `osascript`：前者换成 `systemctl --user`，后者在服务器上没有收件人，退化成 `notify-send`，通常失败，句子留在日志里。改动是五个函数的 `cfg(target_os)` 分支、两份 systemd 单元、`install.sh` 和 `drill.sh` 的 Linux 分支、`release.yml` 多一个 ubuntu job。二进制在 macOS 上 drill 72 条全绿；Linux 的 drill 还没跑，所以 FEATURES 里是「实验性」，见 TODO 2。
- **查证 · Linux x86_64 上 dsh 装得上，npm 11.21 的安装脚本门禁是空操作**。两台机器用 Node 24.23.0 官方 tarball（对照 `SHASUMS256.txt` 校验）装 `@deepseek-ai/dsh@0.2.2-rc.5`：669 个包、1.2 GB、4 到 7 分钟。npm 11.21.3 默认不跑安装脚本（`allowScripts` 门禁），跳过了 4 个：`dsh-subprocess-local` 的 postinstall（给 node-pty 的 `spawn-helper` 补可执行位）、`koffi`、`node-pty`、`protobufjs`。Linux x64 的 node-pty prebuilds 里只有 `pty.node`、没有 `spawn-helper`，两个原生包 `require` 都成功，所以跳过没有后果。在 macOS 上用 npm 11.21.3 装到临时前缀复现了一遍（672 个包）：`spawn-helper` 仍是 `-rwxr-xr-x`，这道门禁对更新器的暂存安装没有影响。
- **踩坑 · `ps -o lstart` 在中文 locale 下解析不出来**。zh_CN 下输出「三 12月  9 12:48:11 2026」，`parse_lstart` 找英文月份失败，`process_started` 返回 0，「pid 比锁还老」永远成立，锁会被当陈旧抢走。macOS 的 launchd job 设了 `LANG=en_US.UTF-8` 所以没中招，从中文终端手敲会中招。改法：macOS 调 `ps` 时带 `LC_ALL=C`；Linux 用 `ps -o etimes=`。
- **实测 · dsh web 在两台 2 核 Ubuntu 上的启动时间**。`systemctl --user restart` 到 3080 应答 401：tencent（2 GB 内存，可用 200 多 MB，load 4）冷启动 31 秒、热启动 12 秒；ali（2 GB，可用 700 多 MB）19 秒、18 秒。更新器的探测窗口是 60 秒，够用，余量大约两倍。
- **发现 · 锁的「pid 比锁还老」判定有 1 秒粒度的边界**。两个时间都截到秒，判定是 `>=`；进程启动后几毫秒写 pid 文件，这一瞬间跨了秒边界，持锁者自己就被判成「比锁老」。概率约等于那几毫秒占一秒的比例，后果是两个更新器并发。没改，记在 TODO 3。
- **决策 · Linux 的 npm 前缀必须归用户**。更新器不用 sudo，前缀在 `/usr/local` 这类 root 目录时每次运行都会失败。`install.sh` 直接拒绝并给出 `npm config set prefix ~/.local/npm-global` 的做法，不去试 sudo。
- **决策 · Linux 的 Release 二进制带 OS 前缀**（`dsh-update-linux-<arch>`）。macOS runner 万一是 Intel，会和 Linux 的 `dsh-update-x86_64` 同名互相覆盖。
- **决策 · 架构单独一份 `ARCHITECTURE.md`**。之前「它怎么工作」散在三处：README 的一段、EVENTS 的十几条决策、代码注释。README 的读者是想装的人，架构是改代码的人才需要；EVENTS 是「当时为什么」，架构是「现在是什么」。所以单独一份，只写「现在怎么工作」和「为什么这样设计」，代码注释里有的细节不重复；README 的对账表挪过去留一句链接；AGENTS.md 把它列在「做任何改动前」第一步，改四个改状态的函数必须同步对应节。维护风险是文档和代码漂移，靠两样压：只写注释里没有的东西（设计理由不随代码变），和把「同步文档」挂进已有的质量门。
- **证伪 · 「读启动日志补插件检查」是个不存在的选项**。按「穷尽设计空间」复盘时把它列为漏掉的选项，以为 dsh 启动时会打印 `SKIPPED` / `DEGRADED` 之类的 boot 摘要。查了三条证据：沙箱里起一个干净的 `dsh web`，stdout 只有一行 URL；那两个词是 dsh-upgrade-guard 自己的，它从浏览器页面的 `window.__DSH_BOOT__` 算出来；`__DSH_BOOT__` 不在静态 `index.html` 里，是服务端注入的，`GET /` 先过 401。要读它更新器就得拿 launch token 换 cookie，也就是持有一个能登录 dsh 的凭据，违反它自己的红线。结论：「新版能启动但插件坏掉，不会回滚」这条已知边界的真解法只有起第二个实例，之前拒了，理由不变。
- **证伪 · `schedule.json` 算不出空闲窗口**。按「穷尽设计空间」把它列为漏掉的选项，以为里面记着定时任务的下次运行时间。查了：7 条任务全是 `kind: after`（一次性延时），`scheduledAt` 全在 10 月 22 到 24 日，早触发过了；没有一条 `rrule`。周期任务才有下次运行，这台机器上一条都没有。「短于 120 分钟的定时任务会让更新永远 pending」这条边界目前是空集。重开条件写死：真有一条 `kind: rrule` 且间隔短于 120 分钟。
- **证伪 · tarball 当不了回滚来源**。量了：`@deepseek-ai/dsh` 的 tarball 2.2 MB，解压 6 MB，536 个文件，不含 `node_modules/`；安装树 1.3 GB 是 339 个 `@deepseek-ai/*` 依赖包，npm 安装时各自从 registry 拉。所以留 tarball 留不下能回滚的东西，要留就得留 339 个 tarball 加一个能重放 npm 解析的东西，那就是 npm cache 本身。现在的设计（旧树留到确认，之后靠 `--prefer-offline` 的 npm cache 或 registry）已经是对的。
- **决策 · 发 Release 二进制，install.sh 优先下载**。CI 已经在 macOS runner 上编过了，多一步 `upload` 就能让没装 cargo 的机器一条命令装上。下载的文件以用户身份跑 `npm` 和 `launchctl`，所以 `SHA256SUMS` 是执行前的门，不过就退回 cargo，绝不带着疑问执行。只发 arm64：只有这台机器验证过，Intel 自动退回源码编译。两条路径都实测：干净 clone 加没有 cargo 的 PATH 装出来的哈希和 Release 一致；篡改过的 SHA256SUMS 被拒。
- **重整 · drill 按「测行为不测实现」过了一遍**。逐条问两个问题：把行为改坏，这条还过不过？只改内部，这条挂不挂？发现四处：阶段 5 直接调 `tree_ok`（内部函数，sh 里靠 source，Rust 里靠专门加的探针），改成通过 `run` 制造一棵缺了前端资源的 `PREV` 加一条 journal，验运行结束时 live 树是完整的；阶段 1 十对 semver 合成一条断言，错了不知道哪对，拆成十条；阶段 10 比最后一行日志去掉时间戳，日志文案是实现，改成比树、pid、journal；阶段 8、9 的 journal 里写 `1` 当 pid，是个魔数，改成 `dead_pid`。阶段 2、3、4、6、6b、7、8、9、11 本来就是行为测试，没动。断言从 62 变 72。
- **踩坑 · 两个 drill 并行会打架**。为了省时间同时起了 sh 和二进进两个 drill，它们共用端口 34567 和一个 launchd label。杀掉一个之后另一个的阶段 3 立刻失败：被杀的那个 launchd 服务还在占端口，新一轮的 `service()` 起的实例绑不上，更新器找不到该回滚的进程。drill 的端口检查只在启动时做一次，所以没拦住。改法：报错时打印占用者的 pid 和命令；README 写明一次只能跑一个。
- **踩坑 · 工作流里 `curl … | sh` 装 rustup 会 `exec` 掉那一步的 shell**。第一次 CI 的 `build` 21 秒就 success，API 里只记了两步、第二步 `conclusion` 是 `null`。日志里 `Rust is installed now` 之后紧接着就是 `cargo:rerun-if-env-changed`，说明后面的步骤全并在同一步里跑，`GITHUB_PATH` 那行根本没执行，job 能过是因为 `ubuntu-latest` 镜像本来就带 cargo。改法：不装任何东西，靠 `rust-toolchain.toml` 让 `cargo` 第一次用时自己装钉死的那一版。好处是钉版本只在仓库里一处，本地和 CI 不可能漂；坏处是第一次 `cargo` 调用多花十几秒下载。
- **踩坑 · `macos-latest` 在托管 runner 上排不上队**。第一次 `workflow_dispatch` 的 `drill` 等了十五分钟被取消，零步执行，注解写「The job was not acquired by Runner of type hosted even after multiple attempts」，另一条 notice 说 arm64 容量受限。换成 `macos-15` 第二次就排上了（实际分到的还是 `aarch64-apple-darwin`）。`timeout-minutes` 从 40 提到 60，因为排队时间算在里面。
- **决策 · `drill` 不在每次 push 上跑**。它一次要装 3 GB、跑十分钟，还要排 macOS 队列；`build` 五步几十秒，够当每次 push 的门。改 `main.rs` 的人本地先跑 `UPDATER=… ./drill.sh`，CI 上的 `drill` 是 PR 上的最后一道。
- **决策 · CI 把 clippy 和 fmt 也当门**。`AGENTS.md` 之前写「零警告才算过」，但只有 `cargo build` 的警告会被看到；clippy 的 16 条和 rustfmt 的 288 行重排是配置 CI 时才清的。

## 2026-12-08

- **决策 · 用 Rust 重写 sh 版**。起因是用户说「shell 太脆弱了」，查了账：`fail()` 里 `rm` 覆盖了 `apply` 的 `$?`，CRITICAL 分支永远走不到（先在 sh 上修了两行装到本机）；`ps -o etimes` 在 macOS 不存在；`date -j -f` 换算 `lstart`；返回码 0/1/2 在三处调用方各自解码；函数写全局变量。这些在 Rust 里分别是 `Result` / `enum`、不需要（锁按 `ps -o lstart` 换算一次，类型化）、一个 crate、真正的 `let`。重写不加功能，磁盘约定不变，所以本机升级时状态不用迁移。drill 不改断言，只加一个 `UPDATER` 变量，两个版本跑同一套 62 条。代价：二进制要信任构建产物，`install.sh` 从源码编译来缩小这个代价。
- **决策 · sh 版停用但保留一个版本周期**。Rust 版本机实装、drill 全绿之后，`dsh-update.sh` 还留在仓库里，README 标「已停用」，drill 默认仍测它。目的是下次动仓库时能对照；TODO 1 记了删除时要一起改的三处。
- **踩坑 · 用 sed 改 drill 来测二进制，是错的路**。第一版想用一个临时 shim 把 `drill.sh` 的 `UPDATER` 指向二进制、再用 sed 重写它抽取 sh 函数的那几行；awk 和 sed 的转义各错一处，setup 阶段就崩了。正确的做法是让 drill 自己认 `UPDATER`，并给二进制加两个只读探针（`newer`、`tree-ok`），单元阶段和端到端阶段用的是同一份代码。
- **踩坑 · `cargo search` 在这台机器上报错**。crates.io 被换成了 tuna 镜像，`search` 不认 `source replacement`，但拉包正常。
- **更正 · 「不做插件」顺手带出了「不做安装器」，这是两件事**。
- **决策 · 不做成 dsh 插件**。插件住在要被重启的进程里，重启这一环做不干净；而且会丢掉「不往宿主装代码」和「不吃插件契约」两条。
- **决策 · 旧树保留到新版被确认，下一轮删掉**。「确认」不需要另加计时：`journal` 本来就只在新版应答后才删。
- **决策 · 关闭「精确判断 turn 在不在跑」**。`/api/` 未鉴权 401；会话目录里只有日志和锁；dsh-autoupdater 在进程内能拿 `agent/status`，但注释写明实测 turn 结束后 status 仍停留 `running`。
- **更正 · Linux 版的工作量**。之前写「只有两处」，实际 launchd 相关的有 7 处。
- **决策 · 状态变更按幂等性重写**。暂存加两次 rename，照 @henlii/dsh-update；换目录到探测通过之间写 `journal`；旧树就是回滚来源；锁按「pid 不比锁老」判定；记录先写临时名再 rename。剃刀时砍掉的「暂存安装」和「快照回滚」以另一种形式加回。
- **踩坑 · macOS 的 `ps` 没有 `etimes`**。
- **踩坑 · launchd 释放 label 是异步的**。
- **决策 · 剃刀砍完之后，按体验优先补三处**。
- **决策 · 先查有没有现成的，没有再自己实现**。读了 16 个仓库的源码，macOS 加 launchd 加免 sudo 加无人值守加回滚这个组合没有现成的。
- **决策 · 砍掉通用化、罕见状态和通知**。
- **决策 · drill 从 12 阶段缩到 7 个**，后来又加回 11、12 个。
- **更正 · 不删公开仓库**。
- **调研 · 做完才查同类，生态里已有十来个 dsh 更新器**。
- **发现 · 原地 `npm i -g` 的两个坑**（@henlii/dsh-update 的事故记录）。
- **教训 · 先查同类再动手**。

## 2026-12-07

- **决策 · 更新器是独立 LaunchAgent，不在 dsh web 里跑**。
- **决策 · 空闲守卫用会话文件 mtime，不用 HTTP API**。
- **决策 · npm 安装失败不钉版本，健康检查失败才钉**。
- **决策 · 只装严格更新的 semver**。
- **实测 · dsh 安装体积和耗时**：解包后 1.3 GB，装一次 25 到 60 秒。
- **实测 · dsh web 干净退出后 launchd 不拉起**。
- **踩坑 · 隔离 dsh 实例要用 `DSH_HOME`，不是 `HOME`**。
- **踩坑 · 自定义健康检查命令不会等端口**。
