# ARCHITECTURE

面向要改这个代码的人。它做什么、怎么装，看 [README.md](README.md)；为什么走到今天这一步，看 [EVENTS.md](EVENTS.md)。这里只写「现在是怎么工作的」和「为什么这样设计」，代码注释里已经有的细节不重复。

## 一句话

一个 Rust 二进制，launchd（macOS）或 systemd user timer（Linux）每小时叫醒它一次。它看磁盘上现在是什么样，决定要不要装新版本；装完重启 `dsh web`，起不来就把旧树换回去。所有状态都在文件系统上，所以被杀在任何一点，下一次都能接着来。

## 三个部分

```
launchd / systemd timer ──每小时──▶ dsh-update run ──kickstart -k / systemctl --user restart──▶ dsh web（另一个 LaunchAgent / user unit）
                          │
                          ├── npm i -g（装到暂存目录）
                          ├── 两次 rename（换目录）
                          └── 文件系统上的状态：journal、pinned、lock、PREV
```

**更新器是独立进程，不是 dsh 的插件。** 它要重启 dsh，而插件住在 dsh 里面；在进程内重启，要么和 launchd 的 KeepAlive 抢端口，要么等 dsh 退出（launchd 下永不发生）。做成插件还会吃 dsh 的插件契约，那个契约每个 rc 都在变。

**`dsh web` 也归 launchd（Linux 上是 systemd --user）管。** `KeepAlive { SuccessfulExit: false }` 和 `Restart=on-failure` 是同一件事：崩溃就拉起，干净退出就躺着。更新器只重启（`kickstart -k` / `systemctl --user restart`），不负责把停掉的服务救活，所以 `run` 开头看一眼服务状态，没在跑就退出。

**状态在磁盘上。** 没有数据库，没有守护进程。四个东西：

| 路径 | 作用 |
| --- | --- |
| `$DSH_HOME/update/journal` | 一行 `from to pid`，从换目录到探测通过之间存在 |
| `$DSH_HOME/update/pinned` | 坏版本加原因，钉住不再重试 |
| `$DSH_HOME/update/lock/` | 目录锁，里面一个 pid 文件 |
| `<prefix>/lib/node_modules/@deepseek-ai/.dsh-update-previous` | 换下来的旧树，回滚来源 |

`journal` 和 `pinned` 先写临时名再 rename，不会被读到半截。

## 一次 `run`

```
lock ─▶ reconcile ─▶ 服务在跑吗 ─▶ latest 比现在新吗 ─▶ pinned 吗 ─▶ 空闲吗
                                                                        │
                    ┌───────────────────────────────────────────────────┘
                    ▼
              apply(latest)
              ├─ 写 journal
              ├─ install_staged：npm 装到 STAGE，校验，mv TREE→PREV，mv STAGE→TREE
              ├─ restart
              └─ probe：60 秒内端口要由一个不是旧 pid 的进程应答 401 或 200
                    │
          ┌─────────┴─────────┐
      Answered            NoAnswer
          │                   │
     删 journal、pinned    fail：钉住，apply(prev)，再探测
```

每一关都是「看现在是什么，决定做什么」，不是「上次打算做什么」。

## 原理一：对账

每次 `run` 开头先看磁盘，不管上次是怎么死的。这是整个设计的核心，`reconcile` 一个函数。

| 磁盘上看到 | 推断上次停在哪 | 做什么 |
| --- | --- | --- |
| 暂存目录在 | 装到一半 | 删暂存 |
| TREE 不完整，PREV 完整 | 第一次 rename 之后 | `mv PREV → TREE` |
| journal 在，TREE 是目标版，**旧 pid 还在应答** | 换目录之后、重启之前 | 撤销换目录，服务不动 |
| journal 在，TREE 是目标版，**没人在应答** | 重启之后、新版没起来 | 补做探测，不应答就回滚 |
| journal 不在，PREV 在 | 上次成功确认了 | 删 PREV，省 1.3 GB |
| journal 在，TREE 不是目标版 | 换目录没发生 | 确保现在磁盘上的版本在跑 |

判断依据是三件能观察到的事：TREE 里 `package.json` 的版本、journal 的内容、端口是谁在应答。不需要「上次执行到第几步」这种记录，那种记录本身就是会被中断破坏的状态。

第三行是关键：「旧 pid 还在应答」说明重启没发生。`probe` 要求应答者的 pid 不等于换目录前的 pid，就是为了区分「新进程起来了」和「旧进程还在」。

`drill.sh` 阶段 7 到 10 各对应表里一行：手工造出那个中间状态，看下一次运行怎么收场。

## 原理二：npm 不碰运行中的树

```
装之前：
  TREE/  ←── 正在跑的 dsh web 从这里读文件

install_staged：
  1. npm i -g --prefix STAGE  →  STAGE/.../dsh/  ←── 新树，TREE 没动
  2. tree_complete(STAGE)：版本对、index.html 在、它引用的资源都在
  3. mv TREE PREV            ←── 第一次 rename
  4. mv STAGE/.../dsh TREE   ←── 第二次 rename
```

两次 rename 之间 TREE 不存在，但那是两个系统调用之间的事，微秒级；进程已经打开的文件不受影响。

npm 起不来、退出非零、或被信号杀死，都是同一个结果：暂存删掉、`journal` 删掉、`apply` 返回 `NotInstalled`，运行中的树没被碰过，也不钉版本。被杀的时候 npm 不留任何输出（小内存机器上 OOM killer 发的就是 SIGKILL），所以 `npm_install` 把信号写进日志。

为什么不能原地 `npm i -g`：npm 重装全局树时先把目录 rename 成隐藏名再写新的；隐藏名已存在（上次中断留下的）时 rename 失败，而 npm 中止前已经删掉了运行中树的一部分。@henlii/dsh-update 实测过 26110 个文件掉到 7251 个。

第 2 步为什么校验前端资源而不只看版本：版本对得上不等于树完整。npm 对缺了客户端 bundle 的树同样退出 0，症状是页面白屏，而端口探测只看得到 401。

## 原理三：回滚不碰网络

换下来的旧树留在 PREV。新版起不来时，`apply(prev)` 发现 PREV 就是需要的版本，走两次 rename 把它换回去，不跑 npm。registry 不可用时也能回滚。

代价是双份磁盘（1.3 GB），所以 PREV 只留到确认。`journal` 只在新版应答后才删，所以「journal 不在、PREV 在」就是已确认的证据，下一次 `reconcile` 开头把它删掉。不需要另加计时。

为什么不留 tarball 代替旧树：`@deepseek-ai/dsh` 的 tarball 只有 2.2 MB、不含 `node_modules/`；1.3 GB 是 339 个依赖包，npm 安装时各自拉。能重放安装的是 npm cache；`npm_install` 目前不传 `--prefer-offline`，每次安装都向 registry 要元数据（TODO 5）。

## 原理四：锁

一个目录。`mkdir` 是原子的，两个进程同时 `mkdir` 只有一个成功。

陈旧判定看两件事：pid 还活着吗，以及那个 pid 是不是比锁还老。后者是因为 pid 会被复用：上次的进程死了，pid 被一个无关进程拿到，只看「pid 在」就会把无关进程当成持锁者。`ps -o lstart` 拿进程启动时间，和锁目录的 mtime 比。两个平台的来源不同：macOS 用 `ps -o lstart=`，带 `LC_ALL=C`（否则中文 locale 下输出「三 12月  9 …」，按英文月份解析失败，启动时间变成 0，持锁者被判成「比锁还老」）；Linux 用 `ps -o etimes=`，procps 直接给经过的秒数，不本地化，也不碰 `struct tm`。

`status` 也会查这把锁，所以能看到「另一个运行在进行」。

## 原理五：只装严格更新的 semver

`latest` 现在指向 rc。机器上如果手动装过更高的 alpha，按「不相等就装」会被降级回 rc。`semver` crate 的 `Ord` 处理预发布版本：`0.2.3-alpha.4 > 0.2.2-rc.5`，`0.2.2 > 0.2.2-rc.5`。

## 外部命令

| 命令 | 用在哪 | 为什么不用 Rust 做 |
| --- | --- | --- |
| `npm view` / `npm i -g` | 读 latest、装新版 | 这是 npm 的工作 |
| `launchctl print` / `kickstart`（macOS） | 看服务状态、重启 | 这是 launchd 的工作 |
| `systemctl --user is-active` / `restart`（Linux） | 同上 | 这是 systemd 的工作 |
| `lsof`（Linux 上没有就用 `ss -ltnpH`） | 看端口归谁 | 没有不需要 root 的 API；`ss` 来自 iproute2，基础系统里通常有 |
| `ps -o lstart`（macOS）/ `ps -o etimes`（Linux） | 看进程启动时间 | 同上；`lstart` 带 `LC_ALL=C` |
| `osascript`（macOS）/ `notify-send`（Linux） | 发通知 | 系统通知只有这个入口；服务器上没有桌面，Linux 上通常没人收到 |

HTTP 探测是自己写的：`TcpStream` 发一个 `GET / HTTP/1.0`，读状态行。dsh web 未鉴权返回 401，鉴权后 200，两个都算活着。

## 两个平台

同一份代码，`cfg(target_os)` 只分在五个函数上：`restart`、`service_state`、`port_owner`、`process_started`、`notify`，加 `Settings::service`（launchd 是 `gui/<uid>/<label>`，systemd 是单元名）。其余差别在安装这一层：

- macOS 的 job 由 plist 的 `RunAtLoad` 加 `StartInterval 3600` 定时；Linux 是 `dsh-update.service`（oneshot）加 `dsh-update.timer`（`OnBootSec=1min` 加 `OnUnitActiveSec=1h`）。timer 要在没有登录会话时也走，得有 linger。
- macOS 的 node 和 npm 在 npm 前缀的 `bin` 里；Linux 上 node 装在哪都行，`install.sh` 把它的目录写进 `DSH_UPDATE_NODE_DIR`，更新器调 npm 时把它放到 PATH 最前面，因为 npm 的 shebang 是 `#!/usr/bin/env node`。
- `systemctl --user` 要找得到会话总线：定时单元和 cron 里没有 `XDG_RUNTIME_DIR`，`systemctl` 这个 helper 在它没设时补上 `/run/user/<uid>`。
- dsh web 的单元名就是 `DSH_UPDATE_LABEL`；`install.sh` 在 `systemctl --user cat` 的输出里找 `@deepseek-ai/dsh/lib/bin.js` 来认它。

## 它不知道的事

- **有没有 turn 在跑。** 用会话目录的 mtime 近似，120 分钟没写入算空闲。进程内拿 `agent.status` 也不可靠：实测 turn 结束后它仍停在 `running`。见 TODO。
- **插件有没有坏。** 只看端口应不应答。启动摘要只在浏览器页面的 `window.__DSH_BOOT__` 里，读它要 launch token，更新器不持有 dsh 的凭据。
- **下次定时任务几点跑。** `schedule.json` 里只有过期的一次性任务，没有周期任务。
- **内存够不够 npm 装。** 更新器不看可用内存就发起暂存安装；npm 的峰值常驻内存约 1.9 GB，内存不够的机器会被 OOM killer 打断（日志点名信号），或者在没有 OOM killer 介入的边缘上整机卡死。见 TODO 4。

前三条都是「不做」而不是「没做」，理由在 [TODO.md](TODO.md)；第四条是待办。

## 代码怎么组织

`dsh-update-rs/src/main.rs` 一个文件，按「从外到内」排：

1. `Settings`：所有机器相关的值从 `$DSH_HOME/update/env` 和环境变量读，只在这一处。
2. `say` / `notify`：两个输出。
3. `version_at` / `tree_complete`：读磁盘。
4. `port_owner` / `answering` / `probe`：看进程。
5. `lock`：互斥。
6. `install_staged` / `apply` / `fail`：改状态。
7. `reconcile`：对账。
8. `run` / `status`：两个入口。

没有 struct 持有可变状态。`Settings` 只读，其余都是传参。`apply` 返回三值 enum `Applied`，这是 sh 版里用退出码 0/1/2 编码、被下一行 `$?` 覆盖过的那个东西，现在是个值。

## 改哪里要看哪一节

| 改什么 | 先读 | drill 里对应 |
| --- | --- | --- |
| `reconcile`、`journal` 的格式 | 原理一 | 阶段 6b、7、8、9 |
| `install_staged`、`tree_complete` | 原理二 | 阶段 5、6 |
| `npm_install` 的失败分支 | 原理二 | 阶段 2b |
| `fail`、`apply` 的 PREV 分支 | 原理三 | 阶段 3、4 |
| `lock`、`process_started` | 原理四 | 阶段 10 |
| `latest_from_registry` 后的比较 | 原理五 | 阶段 1 |
| `restart`、`service_state`、`port_owner`、`process_started`、`notify` 的平台分支 | 外部命令 | 阶段 3、6、10；两个平台同一套 |
