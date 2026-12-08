# TODO

按执行顺序。每条带前置结论或已知坑。「从现有方案抄来的」四条来自 2026-12-08 的调研，见 [EVENTS.md](EVENTS.md)。

## 进行中

（无）

## 计划

### 从现有方案抄来的

- [ ] 1. 装完校验整棵树，不只版本和 `bin.js --version`。前置结论：npm 对缺了客户端 bundle 的树同样退出 0，症状是页面白屏，而 HTTP 探测只看到 401 或 200，发现不了。校验对象：`node_modules/@deepseek-ai/dsh-web-frontend/dist/index.html` 存在，且它引用的每个本地资源存在（2026-12-08 在 0.2.2-rc.5 上确认了路径和 8 个引用）。来源：@henlii/dsh-update 的 `verifyInstallTree`。
- [ ] 2. 安装不再原地 `npm i -g`。前置结论：npm 重装全局树时先把目标目录 rename 成 `.<包名>-<随机串>` 再写新内容；这个隐藏目录若已存在（上次中断遗留），rename 以 ENOTEMPTY 失败，而 npm 中止前已经删掉运行中树的一部分（@henlii/dsh-update 实测 26110 个文件掉到 7251 个）。两条路：装前发现 `<prefix>/lib/node_modules/@deepseek-ai/.dsh-*` 就拒绝并报路径（本机 2026-12-08 没有残留）；装到同文件系统的暂存目录，校验通过再换目录。lc23313/dsh-autoupdate 的做法是等 dsh 退出后再碰安装目录，也可以参考。
- [ ] 3. 回滚改用本地快照。前置结论：dsh-update-checker 把 `@deepseek-ai` 整树复制进备份，回滚直接读盘，不依赖 registry；我们现在的回滚靠 npm 缓存加 registry，两者都不可用时服务会停。dsh 解包后 1.4 GB，要先量复制耗时。
- [ ] 4. 连续失败降级（熔断）。前置结论：lc23313/dsh-autoupdate 连续失败后把自动降为通知再降为关，任何一次成功恢复；我们只钉住健康检查失败的版本，npm 失败会每小时重试。

### 自己的

- [ ] 5. 宿主起不来时先安全模式。前置结论：dsh-restart-autostart 回滚前先隔离第三方插件，因为新版起不来也可能只是插件不兼容；dsh-upgrade-guard 列了五个因契约变化导致插件集体失效的版本。隔离插件要改 profile 配置，先看它们怎么做的。
- [ ] 6. Linux 版：systemd timer 加 `systemctl restart`。前置结论：脚本里和 launchd 有关的只有 `service_state`、`service_restart`、`port_owner` 三个函数，换成 `systemctl is-active` / `restart` 即可，健康探测和状态机不用动。没有 Linux 机器可验证，所以先不做。
- [ ] 7. 更新前精确判断有没有 turn 在跑，替代 mtime 空闲守卫。前置结论：dsh 的会话 HTTP 接口没有文档，鉴权 token 每次重启轮换，跨版本不可靠；文件 mtime 是版本无关的取舍。前提是拿到稳定的只读接口。
- [ ] 8. 通知接到 IM（webhook）。前置结论：脚本在 dsh 之外跑，拿不到它的 QQ bot，只能走 webhook；macOS 通知在 Tailscale 远程场景下看不到。

## 已完成

- [x] 脚本、plist 模板、`install.sh`、`drill.sh`；本机实装，12 个 drill 阶段全绿（2026-12-07）
- [x] 调研现有方案，写进 README 和 EVENTS（2026-12-08）
