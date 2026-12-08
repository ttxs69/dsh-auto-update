# TODO

按执行顺序。每条带前置结论或已知坑。

## 进行中

（无）

## 计划

- [ ] 1. Linux 版：systemd timer 加 `systemctl restart`。前置结论：脚本里和 launchd 有关的只有 `restart` 和 `run` 里的服务状态查询，换成 `systemctl is-active` / `restart` 即可，其余不用动。没有 Linux 机器可验证。
- [ ] 2. 更新前精确判断有没有 turn 在跑，替代 mtime 空闲检查。前置结论：dsh 的会话 HTTP 接口没有文档，鉴权 token 每次重启轮换，跨版本不可靠；文件 mtime 是版本无关的取舍。前提是拿到稳定的只读接口。

## 不做（2026-12-08 决定，理由保留）

- 暂存安装再换目录（@henlii/dsh-update 的做法）。它防的是「安装被打断」这一件事；残留目录检查已经把后果限制成「拒绝再装，等人清理」。
- 回滚用本地快照（dsh-update-checker 的做法）。要复制 1.4 GB；registry 不可用时服务会停，概率低。
- 连续失败熔断（lc23313/dsh-autoupdate 的做法）。registry 坏掉时每小时重试一次，代价可接受。
- 宿主起不来时先安全模式（dsh-restart-autostart 的做法）。回滚本体本身就能解决插件不兼容。
- 测试端口冒烟（dsh-upgrade-guard 的做法）。要起第二个带真实 profile 的实例，会重复连 QQ bot。
- 通知。远程看不到 macOS 通知。
- 通用化（环境变量默认值、安装器、模板渲染）。只服务一台机器。

## 已完成

- [x] 脚本、plist 模板、drill；本机实装，drill 全绿（2026-12-07）
- [x] 调研现有方案，写进 README 和 EVENTS（2026-12-08）
- [x] 按剃刀重写成单文件脚本，drill 从 12 阶段缩到 7 个，仓库去掉 install.sh 和旧 drill 辅助脚本（2026-12-08）
