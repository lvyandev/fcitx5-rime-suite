# macOS 伴侣套件（Fcitx5-macOS + Helper + AI Bridge + WebDAV Sync）

为 [Fcitx5-macOS](https://github.com/fcitx-contrib/fcitx5-macos) 补齐 macOS 原生体验：按 App 自动切换输入法、液态玻璃状态胶囊、TSM Port-7 远控穿透、划词 AI 翻译/润色悬浮卡片、WebPanel 实时 `ofy`/`oai` 辅助栏与跨端毫秒级云剪贴板。

---

## 组件一览

| 文件 | 作用 |
| :--- | :--- |
| `helper/Fcitx5Helper.swift` | 原生 AppKit/Carbon 驻留伴侣 (v3.3)：极简 4 入口无痛热键（`⌥Space` 万能指挥栏、`⌥V` 云剪贴板+离线 Vision OCR、`双击 ⌃` 语音指令、`双击 ⌥` Spotlight 随手查，均由 `~/.config/fcitx5-hotkeys.conf` 3s 热重载）、按 App 自动切中英、Liquid Glass HUD、TSM Port-7 防假切、`SecureEventInput` 泄露告警、`Shift+BackSpace` 一键撤回重选、动态远控 `⌃⌥Space` |
| `scripts/fcitx5-ai-bridge` | 仅监听 `127.0.0.1:19876` 的本地桥接服务 (v5.1)：OpenAI 兼容 LLM 代理（翻译 / 纠错自动回写 `ai_typo_feedback.jsonl` / 语音指令 `/voice-command` / 随手查 `/ask`）+ `clip-hub` SSE 实时推送长连接 |
| `scripts/rime-sync` | 纯系统 `/usr/bin/curl` + `/usr/bin/python3` WebDAV 双向同步（凭据通过 `curl -K -` stdin 传入不落 argv，同步词频、动态变量模板 `rime_templates.txt`、纠错反馈 `ai_typo_feedback.jsonl`，支持 `meta/revision.txt` 1 秒快检跳过与 SHA-256 差量重部署） |
| `scripts/fcitx5-theme` | 终端一键切换皮肤、横竖排布局与预编辑模式（`fcitx5-theme list`） |
| `scripts/fcitx5-safe-restart` | 安全重启并修复 Fcitx5-macOS Beast HTTP socket 死锁 |
| `webpanel/dict-assist/index.js` | WebPanel 插件：英文音标释义 + 色值真彩色圆点 + `ofy`/`oai` 异步结果栏 + 零占槽时间戳/进制/存储/汇率即时换算 |
| `webpanel/custom.css` & `themes/` | 4 套自适应日夜主题：`liquid-blue`（macOS 26 液态玻璃）、`clean-blue`、`wetype-pro`、`apple-tahoe` |
| `config/karabiner-rules.json` | Karabiner-Elements 复杂规则：短按 `CapsLock` 切输入法 / 长按大写锁定、RustDesk 窗口内穿透 `⌃⌥Space`、中文态成对符号自动补全 |
| `config/fcitx5-app-rules.conf` | 按 Bundle ID 自动切换 `en` (ABC) / `zh` (Fcitx5) 规则，修改后热生效 |
| `config/fcitx5-hotkeys.conf` | 全局热键配置文件（默认 `⌥Space` / `⌥V` / `双击 ⌃` / `双击 ⌥`，可选解锁独立 `translate`/`polish` 等直达键，保存后 3 秒热重载） |

---

## 安装与配置

### 1. 前置依赖
- 安装 [Fcitx5-macOS](https://github.com/fcitx-contrib/fcitx5-macos/releases)（启用 Rime 插件与 WebPanel）
- 安装 Xcode Command Line Tools（`xcode-select --install`，用于编译 `Fcitx5Helper.swift`）
- （推荐）安装 [Karabiner-Elements](https://karabiner-elements.pqrs.org/) 并导入 `config/karabiner-rules.json`

### 2. 运行安装脚本
```bash
cd macos
# 推荐：如果你有本机 Apple Development 证书，指定 CODESIGN_IDENTITY 可避免后续重编译重置「辅助功能」授权
# CODESIGN_IDENTITY="Apple Development: Your Name (TEAMID)" ./install.sh
./install.sh
```

### 3. 填入个人配置（零明文进仓库）
编辑 `~/.config/fcitx5-suite/suite.env`（已自动设为 `0600`）：
```bash
WEBDAV_BASE_URL="https://webdav.example.com/RimeSync"
WEBDAV_LAN_URL="http://192.168.1.10:5005/RimeSync"   # 可选，局域网毫秒级剪贴板加速
WEBDAV_USERNAME="your-user"
WEBDAV_PASSWORD="your-pass"

AI_API_URL="https://api.openai.com/v1/chat/completions"
AI_API_KEY="sk-..."
AI_MODELS="gpt-4o-mini,deepseek-chat"
```

### 4. 授权与启动
1. 在「系统设置 → 隐私与安全性 → 辅助功能」勾选 `~/Applications/Fcitx5Helper.app`（供 `⌃⌥E/R/W/B` 划词获取文本）。
2. 加载三个常驻服务：
   ```bash
   UID_NUM=$(id -u)
   launchctl bootstrap gui/$UID_NUM ~/Library/LaunchAgents/org.fcitx5suite.ai-bridge.plist
   launchctl bootstrap gui/$UID_NUM ~/Library/LaunchAgents/org.fcitx5suite.helper.plist
   launchctl bootstrap gui/$UID_NUM ~/Library/LaunchAgents/org.fcitx5suite.rime-sync.plist
   ```
3. （推荐）在 Fcitx5 全局配置启用 `AllowInputMethodForPassword=True`、`ShowPreeditForPassword=True`，防止 Chromium/Electron 误触 `SecureEventInput` 锁死中文输入（原生密码框仍由系统保持 ABC），详见 [docs/SECURE_INPUT_TROUBLESHOOTING.md](../docs/SECURE_INPUT_TROUBLESHOOTING.md)。
4. 切换皮肤示例：
   ```bash
   fcitx5-theme set liquid-blue   # macOS 26+
   fcitx5-theme set clean-blue    # macOS 15 及以下
   ```
