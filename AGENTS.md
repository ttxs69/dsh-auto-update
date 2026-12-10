# AGENTS.md

`dsh-auto-update`：让 macOS 上的 DSH 跟住 npm `latest`、并安全重启 `dsh web` 的 launchd job。面向用户的事实以 [README.md](README.md) 为准；本文件只写在这个仓库里工作时要遵守的规则。

## 做任何改动前

1. 读 [ARCHITECTURE.md](ARCHITECTURE.md) 里要改的那部分（文末有「改哪里要看哪一节」的表），知道现在为什么是这样设计的。
2. 读 [FEATURES.md](FEATURES.md) 找到要改的功能行，确认它由哪段代码、哪个 drill 阶段负责。
3. 看 [TODO.md](TODO.md) 里是否已有相关待办、前置结论或「不做」的理由；有就沿用，不重新推导。

## 红线

- 不写个人路径和 label：代码默认 `com.example.*`，机器相关的值只出现在渲染后的 plist 和 `~/.dsh/update/env` 里。
- `drill.sh` 只在 `/tmp/dsh-update-drill.*` 里装东西，用 `DSH_HOME` 隔离，不碰 `~/.dsh`；改它时保持这两点。
- 不把真实 token、启动 URL 写进仓库。
- 每个改状态的操作都要能从磁盘上现在的状态收敛：被杀在任何一点，下一次运行要么补完要么撤销。改了 `apply`、`install_staged`、`reconcile`、`fail` 中的任何一个，都要在 `drill.sh` 里有对应的「上一次停在这里」阶段，并同步 [ARCHITECTURE.md](ARCHITECTURE.md) 里对应的那一节（文末有「改哪里要看哪一节」的表）。
- 磁盘上的约定（`journal`、`pinned`、`.dsh-update-*` 目录、`update/env`）是和 sh 版共用的；改它们要同时改 `dsh-update.sh` 或者先把它删掉。

## 质量门（唯一入口）

```sh
(cd dsh-update-rs && cargo build --release --locked)   # 零警告才算过
(cd dsh-update-rs && cargo clippy --release --locked -- -D warnings && cargo fmt --check)
sh -n dsh-update.sh drill.sh drill/service.sh install.sh
QUICK=1 ./drill.sh                             # 约 2 分钟：改的时候快速反馈，不算全绿
./drill.sh                                     # 约 10 分钟，临时占约 3 GB；测 sh 版
UPDATER=$PWD/dsh-update-rs/target/release/dsh-update ./drill.sh   # 测二进制；改了 main.rs 必须全绿
```

依赖在 `dsh-update-rs/vendor/`（`semver` 一个包）：改了 `Cargo.toml` 之后在 `dsh-update-rs/` 里跑 `cargo vendor vendor`，和 `.cargo/config.toml` 一起提交。发版的 Linux 二进制是在官方 `rust:<版本>-alpine` 镜像里编的 musl，镜像版本从 `rust-toolchain.toml` 读。

CI 跑的是上面同一组命令（`.github/workflows/ci.yml`）：`build` 和 `musl` 每次 push，`drill` 在 PR 和手动。`drill` 在 CI 上一次十分钟加排队，所以本地改完先自己跑，别拿 CI 当第一次反馈。

## 跟踪文档

[TODO.md](TODO.md) 待办（按序、带前置结论）；[PROGRESS.md](PROGRESS.md) 已完成（倒序、带 commit）；[FEATURES.md](FEATURES.md) 功能清单（状态 / 实现 / 验证）；[EVENTS.md](EVENTS.md) 带日期的事件与决策（只追加）。每个有实质改动的提交至少更新一份。

## 提交

Conventional Commits 英文标题（`feat:` / `fix:` / `docs:` / `chore:`），正文可中文。
