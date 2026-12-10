# PROGRESS

已完成的工作，按时间倒序。每条带 commit，细节看 commit 本身；待办看 [TODO.md](TODO.md)，功能清单看 [FEATURES.md](FEATURES.md)，带日期的事件看 [EVENTS.md](EVENTS.md)。

## 2026-12-10

- **v0.2.1**（`71e03de`，tag 触发的 run 48470487468，五个 job 一次全过）：第一个发 musl 的版本，程序本身和 v0.2.0 相同。产物 `dsh-update-arm64`、`dsh-update-linux-aarch64`（594 KB）、`dsh-update-linux-x86_64`（607 KB）、`SHA256SUMS`。发布后的核对在一台 Linux 真机上做（本机到 GitHub 的产物下载当时不通，四次超时）：`curl` 一次下载成功，`sha256sum -c SHA256SUMS` 三个都 OK；x86_64 的在那台 Ubuntu 24.04 上带着真实配置跑 `status` 正常，aarch64 的拿到 Ubuntu 22.04（glibc 2.35）上跑过探针，两个都是 0 个 `GLIBC_` 引用。
- **发版三项改进：musl、vendor、下载根**：Linux 二进制改成官方 alpine 镜像里构建的静态 musl，`release.yml` 的 Linux job 不再绑 ubuntu-22.04，上传前验证静态和可执行；`ci.yml` 加 `musl` job 每次 push 在两个架构上验证。依赖 vendor 进仓库（`semver`，188 KB），`install.sh` 的源码回退改成 `--locked --offline`。新增 `DSH_UPDATE_DOWNLOAD_BASE` 覆盖下载根。本地验证：两个架构的 musl 二进制各在一台 glibc 真机上跑过探针；空的 `CARGO_HOME` 加 `--offline` 能编过；下载根的三种情况在 macOS 和 Linux 上各验一遍。依据见 EVENTS 当天的调研条目。推上去之后 CI 的 `musl` job 第一次在真 runner 上执行（run 48452963508）：两个架构都构建成功，但验证步骤执行不了重定向写出的文件（没有可执行位）；补上 `chmod` 后 run 48453291777 两个架构全过。
- **v0.2.0：Linux 的 Release 二进制**（`bce11c9`、`6e1997c`、`5cafc68`、`17f5b7b`）：`release.yml` 的 Linux job 改成矩阵 `ubuntu-22.04` 和 `ubuntu-22.04-arm`，产物 `dsh-update-linux-x86_64`、`dsh-update-linux-aarch64`，都在 22.04 上构建。Release 对象改由 ubuntu 上的 `create` job 先建，三个构建互相独立；新增手动入口，可以从 `main` 重建一个已有的 tag。v0.2.0 最终由手动触发的 run 48361958074 发布，四个产物齐全；tag 自己的两次运行都被 macOS arm64 队列取消（见 EVENTS）。两个 Linux 二进制在目标环境上跑过只读探针，`install.sh` 的下载函数对着本地服务验过三种目标名和「校验和不符必须拒绝」。版本号升到 0.2.0。
- **删掉容器调研笔记**：它回答的是「打包成镜像」，不是要解决的问题；对应的提交在推送前改写掉，只留下内存数字的更正。

## 2026-12-09

- **Linux 支持**（`d399a85`）：五个函数按 `cfg(target_os)` 分支（`systemctl --user restart` 和 `is-active`、没有 lsof 时用 `ss`、`ps -o etimes`、`notify-send`），新增 `DSH_UPDATE_NODE_DIR`，`systemd/dsh-update.service` 和 `.timer`，`install.sh`、`drill.sh`、`release.yml` 的 Linux 分支。npm 被信号杀死时日志点名信号，drill 加阶段 2b。二进制在 macOS 和 Linux（Ubuntu 24.04 arm64，OrbStack 虚拟机）各 82 条全绿；Linux 上 `install.sh` 实跑一遍，并由 timer 的单元触发一次 rc.4 升 rc.5。x86_64 的 Linux 没跑过 drill，见 TODO 2。
- **Release 二进制，`install.sh` 不再需要 cargo**（`722887f`）：`release.yml` 在 `v*` tag 上编 arm64 二进制，附 `SHA256SUMS`；`install.sh` 先下载并校验，没有 Release、校验不过、或 `DSH_UPDATE_FROM_SOURCE=1` 时退回 cargo。校验是门：这个二进制以用户身份跑 `npm` 和 `launchctl`。两条路径都实测过：干净 clone 加没有 cargo 的 PATH 装出来的哈希和 Release 一致；篡改过的 `SHA256SUMS` 被拒。v0.1.0 是第一个 Release。
- **drill 按「测行为不测实现」重整**（`b10f50c`）：阶段 5 从直接调 `tree_ok` 改成通过 `run` 驱动，验「坏树不会被换上去」这个可观察的承诺；阶段 1 拆成每对一条断言，失败能看见是哪一对；阶段 10 不再比日志整句，改比树、pid、journal 三个可观察量；阶段 8、9 的 journal 里的 `1` 改成有名字的 `dead_pid`。两个版本各 72 条全绿。
- **GitHub CI**（`93b8cf9`、`f59a372`、`626d976`）：`build` 在 ubuntu 上每次 push 跑，`drill` 在 `macos-15` 上 PR 和手动跑。钉版本靠 `rust-toolchain.toml`，工作流里不装任何东西。顺带把 clippy 的 16 条清掉、`cargo fmt` 过了一遍，本地 drill 仍 62 条。CI 上的 drill 第一次排不上队被取消，换 `macos-15` 后 62 条全绿（run 48105517109）。

## 2026-12-08

- **用 Rust 重写**（`547fd4f`）：`dsh-update-rs/src/main.rs`，一个 450 KB 的二进制，子命令 `run`、`status`，另加两个只读探针 `newer`、`tree-ok` 给 drill 用。行为和磁盘约定与 sh 版完全一致，升级不用迁移状态。退出码多态换成 `enum Applied`，`$?` 覆盖那类 bug 从根上没了；semver 交给 crate；锁判定不再解析 `ps` 的输出。drill 加 `UPDATER` 变量和 `IS_SH` 分支，两个版本跑同一套 62 条断言，都全绿。`install.sh` 改成用 cargo 编译、装二进制、删掉旧的 sh 入口。本机已换成二进制。sh 版停用保留一个版本周期。
- **安装回到一条命令**（`964ce2a`）：`install.sh` 只问 dsh web 的 launchd label，自己找 node、npm、前缀，渲染 plist，加载 job，当场跑一次检查再打印 `status`。
- **TODO 清零**（`c0683ba`）：旧树的清理策略做掉；「精确判断 turn 在不在跑」关闭；Linux 版降为不做。
- **按幂等性重写状态变更**（`79a27ed`）：暂存加两次 rename、`journal`、对账步骤、陈旧锁按「pid 不比锁老」判定。
- **体验优先的三处修补**（`97745ce`）：`status` 给结论行和 last change、手动运行读 `~/.dsh/update/env`、回滚带原因并通知。
- **按剃刀重写**（`9edd518`）：先查有没有现成的（读了 16 个仓库的源码），结论是没有，自己实现的范围只限 launchd 上的触发、空闲检查、重启、探测、回滚。
- **调研现有方案**（`7a9f37d`）。
- **初始版本**（`44297a0`）：一个 POSIX sh 脚本加 launchd job，12 个 drill 阶段 50 条断言全绿。

## 2026-12-07

- **初始版本：检查 latest、升级、重启、健康检查、回滚**（`44297a0`）。
