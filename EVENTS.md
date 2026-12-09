# EVENTS

带日期的事件日志：发布、故障、外部事件、关键决策。只追加，不改写。

## 2026-12-09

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
