# 多端远控输入法穿透架构（RustDesk / ToDesk / macOS ↔ macOS / Android → macOS）

在使用 RustDesk、ToDesk 等远程桌面软件进行多台设备互控时，输入法通常会遭遇四大顽疾：
1. **本机抢键**：在控制端按 `CapsLock` 或 `Ctrl+Space` 切了本机输入法，远端毫无反应；
2. **热键互咬**：控制端与受控端如果同时静态注册全局 `Ctrl+Opt+Space`，远控窗口内的热键会被控制端自己截胡，传不到对端；
3. **macOS CJK 假切 Bug**：后台守护进程调用标准 `TISSelectInputSource` 切换到 Fcitx5 中文时，菜单栏图标变成了小企鹅，但前台 Electron/Chromium/终端窗口实际上仍卡在英文；
4. **手机远控乱码**：Android 手机在 RustDesk 中打中文时，由于输入法开启了组合预览（Preedit / Composing），远控客户端将拼音按键逐个发给远端电脑，导致「分」变成 `ff`。

本套件通过一套四向对称架构彻底解决以上全部问题。

---

## 一、四向互控工作矩阵

| 方向 | 控制端行为 | 受控端行为 |
| :--- | :--- | :--- |
| **Mac A → Mac B** | 切进 RustDesk/ToDesk 时 `Fcitx5Helper` 自动将本机切到系统 `ABC`，并**动态 `UnregisterEventHotKey` 暂停本机 `⌃⌥Space`**；Karabiner 将短按 `CapsLock` / `⌃Space` 穿透映射为 `⌃⌥Space` | Mac B 未处于远控客户端前台，其 `Fcitx5Helper` 保持注册 `⌃⌥Space`；收到热键后走底层 **TSM Port-7** 精准在 `ABC` ↔ `Fcitx5 中文` 间切换并弹出胶囊 HUD |
| **Mac B → Mac A** | 完全对称！Mac B 切进远控客户端自动切 `ABC` 并暂停本机 `⌃⌥Space` 透传 | Mac A 的 `Fcitx5Helper` 接收 `⌃⌥Space` 并走 TSM Port-7 精准切换 |
| **Android → 任意 Mac** | `CapabilityFlag.kt` 识别 `rustdesk` / `todesk` 包名并自动关闭 Preedit；手机本地用小鹤双拼选词完成后，以原子 `commitText` 注入完整中文 Unicode | 建议目标 Mac 保持在 `ABC`（避免手机发来的字符再被远端 Rime 二次截胡）；需要时可通过手机远控快捷栏发 `⌃⌥Space` 切换远端中英 |

---

## 二、核心技术细节

### 1. 对称动态 `Ctrl+Option+Space`（`Fcitx5Helper.swift`）
只要启动时加上 `--remote-toggle-hotkey`（安装脚本的 LaunchAgent 默认开启），`Fcitx5Helper` 会在每次 `NSWorkspace.didActivateApplicationNotification` 触发时检查前台 App：
- 当前台属于 `remoteOverlayApps`（RustDesk / ToDesk / Sunlogin / UU Remote / Microsoft RDP / UTM）时：
  1. 记住切入前的输入法状态，强制把本机切为 `ABC`；
  2. 调用 Carbon `UnregisterEventHotKey` 临时注销本机 `⌃⌥Space`，确保组合键 100% 透传给远端；
- 离开远控 App 时：
  1. 立刻重新 `RegisterEventHotKey` 恢复本机 `⌃⌥Space` 监听，随时准备被另一台设备远控；
  2. 自动恢复切入远控前的本机输入法。

### 2. 突破 macOS 后台 CJK 假切：原生 TSM Port-7 通路
当后台工具直接调用公开 API `TISSelectInputSource` 切到中文输入法（CJK IMK）时，macOS 的 Text Services Manager 往往不会把切换事件同步给当前拥有键盘焦点的进程。

`Fcitx5Helper.swift` 的 `sendTSMInputSource(_:to:)` 复用了 macOS 系统菜单栏点击输入法相同的底层 Mach 消息通路：
1. 通过 `CPSGetKeyFocusProcess` + `GetProcessPID` 获取真实键盘焦点进程 PID（比 `frontmostApplication` 更准确，能穿透浮层与子进程）；
2. 通过 `_CreateFlattenedInputSource` 序列化目标 `TISInputSource`；
3. 向焦点进程的 `com.apple.tsm.portname` Mach 端口发送 `msgID = 7` 请求，确保目标进程（包括 Electron / Chromium / IDE）即时切换输入法，无需点击菜单栏。

### 3. macOS 受控端必备权限（非常重要！）
若使用 RustDesk 远控 macOS 时出现「画面可见但键盘完全无响应」，请检查受控端（以及双向互控的两台 Mac）：
- 打开 **系统设置 → 隐私与安全性 → 输入监控（Input Monitoring）**，确认已勾选 **`RustDesk`**（`kTCCServiceListenEvent`），并在勾选后重启 RustDesk 服务；
- 同步确认 **辅助功能（Accessibility）** 与 **屏幕录制（Screen Recording）** 均已授权给 `RustDesk`。

### 4. Android 远控免截断（`CapabilityFlag.kt`）
在 `android/patches/fcitx5-android-0.1.3.patch` 中，对 `CapabilityFlag.kt` 扩展了远控客户端包名匹配（包含 `rustdesk`、`todesk` 等常见远控 App），强制开启无 Preedit 提交模式，彻底消除「中文被拆成双拼字母逐字发往远端」的体验问题。
