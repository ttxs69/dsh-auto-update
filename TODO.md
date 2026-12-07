# TODO

按执行顺序。每条带前置结论或已知坑。

## 进行中

（无）

## 计划

- [ ] 1. Linux 版：systemd timer 加 `systemctl restart`。前置结论：脚本里和 launchd 有关的只有 `service_state`、`service_restart`、`port_owner` 三个函数，换成 `systemctl is-active` / `restart` 即可，健康探测和状态机不用动。没有 Linux 机器可验证，所以先不做。
- [ ] 2. 更新前精确判断有没有 turn 在跑，替代 mtime 空闲守卫。前置结论：dsh 的会话 HTTP 接口没有文档，鉴权 token 每次重启轮换，跨版本不可靠；文件 mtime 是版本无关的取舍。前提是拿到稳定的只读接口。
- [ ] 3. 回滚的离线保障：装新版前把上一版 tarball 存到 `~/.dsh/update/`。前置结论：现在靠 npm 缓存加 `--prefer-offline`，缓存被清且 registry 不可达时回滚会失败；dsh 解包后 1.4 GB，存目录太贵，tarball 的大小还没量过。
- [ ] 4. 通知接到 IM（webhook）。前置结论：脚本在 dsh 之外跑，拿不到它的 QQ bot，只能走 webhook；macOS 通知在 Tailscale 远程场景下看不到。

## 已完成

- [x] 脚本、plist 模板、`install.sh`、`drill.sh`；本机实装，12 个 drill 阶段全绿（2026-12-07）
