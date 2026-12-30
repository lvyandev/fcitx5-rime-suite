# macOS 输入法疑难排障指南（SecureEventInput 锁死 & Fcitx5 Socket 死锁）

本文档整理了在 macOS（尤其是 macOS 15–26 与 Chromium/Electron 应用高频使用场景）下 Fcitx5 偶发「切了中文却打不出中文」与「前台应用卡死」的两大底层根因与根治方案。

---

## 问题一：在 Electron / IDE / 终端内偶发「完全打不了中文，切输入法也无效，过一会儿又好了」

### 1. 根因分析
macOS 提供了一套系统级安全输入锁 `EnableSecureEventInput()`（用于密码框防止键盘记录）。某些 Chromium/Electron 应用、终端或远程桌面组件在关闭密码弹窗或切换窗口时，偶发**未配对调用 `DisableSecureEventInput()`**，导致系统全局陷入 `SecureEventInput = true` 状态：
- Fcitx5 默认配置 `AllowInputMethodForPassword=False`，一旦检测到全局安全输入开启，就会主动退让拒绝接管按键；
- 同时部分全局 `CGEventTap` 监听也会被系统静默阻断，表现为键盘快捷键和中文输入同时失效。

### 2. 如何现场确认
运行以下命令查看当前是否有进程泄露了安全输入锁：
```bash
ioreg -l -w 0 | grep kCGSSessionSecureInputPID
```
如果输出非零 PID，即证明该进程正锁死系统安全输入。

### 3. 本套件的三重根治防线
1. **Fcitx5 免疫全局误锁（推荐开启）**：
   通过 Fcitx5 本地 socket 配置开启密码态容错（注意：macOS 原生系统密码框本身会由系统 TSM 强制切到 `ABC`，不会因为此项在密码框误出中文，但可彻底免疫 Electron 泄露 `SecureEventInput` 造成的全系统中文失灵）：
   ```bash
   curl -fsS --unix-socket /tmp/fcitx5.sock \
     -X POST http://fcitx/config/global \
     -H 'Content-Type: application/json' \
     -d '{"Behavior":{"AllowInputMethodForPassword":"True","ShowPreeditForPassword":"True"}}'
   ```
2. **实时泄露告警 HUD（`Fcitx5Helper.swift` 内置）**：
   `Fcitx5Helper` 在切换 App 或切换输入法时会读取 `IsSecureEventInputEnabled()` 与 IOKit `kCGSSessionSecureInputPID`。一旦在非密码管理器中检测到安全输入锁泄露，立即弹出红色胶囊告警指明占用进程名与 PID；此时按 **`Ctrl+Cmd+Q` 锁屏再指纹解锁**（或重启对应 App）即可秒级解除系统级锁。
3. **无全局 `CGEventTap` 冲突**：
   若使用 Karabiner-Elements 处理成对符号自动补全，`Fcitx5Helper` 启动时默认带 `--no-autopair`（不创建全局 `CGEventTap`），避免多事件钩子在 Electron/远控场景叠加引发丢键或延迟。

---

## 问题二：配置/重启后 Fcitx5 假死，导致前台应用输入框冻结

### 1. 根因分析
部分版本的 Fcitx5-macOS 在收到 `SIGTERM`（如普通 `pkill Fcitx5`）时，若同时有外部请求正在访问 `/tmp/fcitx5.sock`（Boost.Beast HTTP worker），可能触发主线程与 HTTP 线程之间的锁顺序死锁。进程僵死但仍挂着 IMK 输入会话，导致前台 App 的主线程卡在 `IMKInputSession` 等待超时。

### 2. 安全重启与急救脚本
本套件提供 [macos/scripts/fcitx5-safe-restart](../macos/scripts/fcitx5-safe-restart)：
1. 先清理所有挂在 `/tmp/fcitx5.sock` 上的客户端进程；
2. 用 `killall -9 Fcitx5` 绕开 SIGTERM 竞态并删除残留 `/tmp/fcitx5.sock`；
3. 拉起全新 `Fcitx5.app`，并探活 `/tmp/fcitx5.sock` `GET /config/global` 确认无阻塞返回。

日常修改 Fcitx5 配置文件后，请始终使用：
```bash
fcitx5-safe-restart
```
若需要在 Fcitx5 停止状态下写入配置（防止退出时被内存中旧配置覆盖）：
```bash
fcitx5-safe-restart --exec-stopped 'cp my.conf ~/.config/fcitx5/conf/webpanel.conf'
```
