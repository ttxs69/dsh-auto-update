# FEATURES

功能清单：每条写明它做什么、在哪实现、怎么验证。状态：可用 · 实验性 · 进行中 · 计划 · 不做。实现在 `dsh-update-rs/src/main.rs`，括号里是函数名。

| 功能 | 状态 | 实现 | 验证 |
| --- | --- | --- | --- |
| 每小时检查 `latest`，有更新就装并重启 dsh web | 可用 | `run_locked`、`apply`；plist `StartInterval` | `drill.sh` 阶段 6 |
| 不降级：只装严格更新的 semver | 可用 | `semver` crate 的 `Ord` | `drill.sh` 阶段 1（通过 `newer` 探针） |
| 空闲检查：会话树 120 分钟内有写入就不动 | 可用 | `sessions_busy`，`--force` 跳过 | `drill.sh` 阶段 2 |
| 暂存安装、整树校验、两次 rename 换目录；运行中的树全程不被碰 | 可用 | `install_staged`、`tree_complete` | `drill.sh` 阶段 5、6（通过 `tree-ok` 探针） |
| 探测：端口由一个不是重启前的进程应答 401 或 200 | 可用 | `probe`、`port_owner`、`http_status` | `drill.sh` 阶段 3、6 |
| 回滚：旧树换回去，不碰网络；钉住版本和原因；发一条通知（macOS 通知中心，Linux `notify-send`） | 可用 | `fail`、`apply` 的 `prev` 分支、`notify` | `drill.sh` 阶段 3、4 |
| 对账：换目录后重启前被杀则撤销；重启后没应答被杀则回滚；换到一半被杀则挪回旧树 | 可用 | `reconcile`、`journal` | `drill.sh` 阶段 7、8、9 |
| npm 装到一半被杀：日志点名信号，树、服务 pid、记录都不变，不钉版本 | 可用 | `npm_install` 的失败分支 | `drill.sh` 阶段 2b |
| 记录和钉住的文件先写临时名再 rename | 可用 | `write_atomic` | 人工 |
| 陈旧锁：pid 不在或比锁还老就清掉 | 可用 | `lock`、`process_started` | `drill.sh` 阶段 10 |
| `status` 一行给结论和下一步，previous 带体积 | 可用 | `status`、`state_line` | `drill.sh` 阶段 2、4、6b |
| 手动运行从 `~/.dsh/update/env` 读机器设置 | 可用 | `Settings::load` | `drill.sh` 阶段 11 |
| 一条命令安装：自己找 label（macOS）或 user 单元（Linux），下载 Release 二进制并校验 SHA256SUMS（不过就退回 cargo），渲染 plist 或 systemd 单元，加载 job，当场跑一次 | 可用 | `install.sh`、`systemd/dsh-update.service`、`systemd/dsh-update.timer`、`.github/workflows/release.yml` | v0.2.0：下载函数对着本地服务验过 macOS arm64、Linux x86_64、Linux aarch64 三种目标名，篡改校验和被拒绝；两个 Linux 二进制在目标环境上跑过只读探针。 干净 clone、PATH 里没有 cargo：下载、校验、装上，哈希和 Release 一致；篡改过的 SHA256SUMS：拒绝、退回源码；`DSH_UPDATE_DOWNLOAD_BASE` 指向本地服务：从那里下载，地址指错时失败而不退回 GitHub（macOS 和 Linux 各验一遍）。Linux：在虚拟机上实跑，自己找到 `dsh-web.service`，没有 Release 二进制时退回源码编译，首装那一屏是 `up to date` |
| 依赖 vendor 进仓库：源码回退用 `--offline` 编译，不碰 registry，在连不上 crates.io 的网络里也能回退 | 可用 | `dsh-update-rs/vendor/`、`dsh-update-rs/.cargo/config.toml`、`install.sh` 的 `build_from_source` | 空的 `CARGO_HOME` 加 `--offline` 能编过，Cargo.lock 不变；vendor 目录 188 KB、25 个文件 |
| 发版：打 `v*` tag，CI 编 macOS arm64 和 Linux x86_64、aarch64 三个二进制，附一份 `SHA256SUMS`；Linux 的两个是静态 musl，在官方 alpine 镜像里构建，不依赖系统 glibc | 可用 | `release.yml` | v0.1.0，run 48213488183（只有 macOS arm64）；v0.2.0，run 48361958074（Linux 还是 glibc 版）；musl 构建由 CI 的 `musl` job 每次 push 验证，两个架构的二进制各在一台 glibc 真机上跑过探针；v0.2.1 是第一个发 musl 的版本，见 PROGRESS |
| 端到端验证：真 npm 安装、真 launchd 或真 systemd --user、真 dsh web；同一套断言测 sh 和二进制；全部通过 `run` / `status` 驱动，不碰内部函数 | 可用 | `drill.sh`、`drill/service.sh` | 2026-12-09 二进制在 macOS 和 Linux（arm64 虚拟机）各 82 条全绿；sh 版 72 条是 2026-12-08，macOS |
| CI：每次 push 做 build / musl / clippy / fmt / test / sh -n / 探针，PR 和手动跑 drill | 可用 | `.github/workflows/ci.yml`、`dsh-update-rs/rust-toolchain.toml` | run 48105517109：build 和 drill 都 success |
| 与现有方案的差异 | 可用 | `README.md`「现有方案」 | 2026-12-08 调研，见 EVENTS |
| 架构文档：三个部分、五个原理、它不知道的事、改哪里看哪一节 | 可用 | `ARCHITECTURE.md` | 改 `apply` / `install_staged` / `reconcile` / `fail` 必须同步对应节（AGENTS.md 红线） |
| 精确判断有没有 turn 在跑，替代 mtime | 不做 | — | 进程内外都没有比 mtime 更可靠的信号，见 TODO |
| Linux / systemd user timer | 可用（arm64 验证过，x86_64 没跑过 drill） | `restart`、`service_state`、`port_owner`、`process_started`、`notify` 的 `cfg(target_os)` 分支；`systemd/dsh-update.service`、`systemd/dsh-update.timer`；`install.sh` 和 `drill.sh` 的 Linux 分支 | Ubuntu 24.04.5 arm64（OrbStack 虚拟机）drill 82 条全绿；由 timer 的单元触发一次 rc.4 升 rc.5，21 秒；跨目标 `cargo clippy --target x86_64-unknown-linux-gnu -- -D warnings` 无警告；见 TODO 2 |
| 做成 dsh 插件 | 不做 | — | 重启这一环在进程内做不干净，见 EVENTS |
| 连续失败熔断 | 不做 | — | 代价是 registry 坏掉时每小时重试 |
| 宿主起不来时先安全模式 | 不做 | — | 回滚本体已能解决插件不兼容 |
| 成功和推迟的通知 | 不做 | — | 这两件事不打扰人，状态看 `status` |
