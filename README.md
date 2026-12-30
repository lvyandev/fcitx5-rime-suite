# Fcitx5 + Rime 全端智能输入法套件（macOS / Android / AI 词库管家）

> 一套面向 **macOS + Android + 自建 WebDAV / Linux 服务端** 的 **Fcitx5 + Rime（雾凇小鹤双拼 + 万象 LTS 语法模型）** 全栈配置、原生伴侣工具与 AI 增强工程方案。
>
> 目标：**消灭传统输入法错误联想与多端割裂**——实现跨设备统一手感、毫秒级云剪贴板、远控无痛切中英、原生液态玻璃 UI、离线语音转写，以及服务端每日增量 AI 词库治理与一键回滚。

---

## 架构总览

```mermaid
flowchart LR
    MacA["macOS 主力机<br/>Fcitx5-macOS + Fcitx5Helper v3.3<br/>极简 4 入口热键 + AI Bridge v5.1"] <-->|"1h 轻量快检 / WebDAV"| DAV["自建 WebDAV<br/>RimeSync/"]
    MacB["macOS 备机 / 远控目标<br/>Fcitx5-macOS + TSM Port-7<br/>动态 ⌃⌥Space 热键"] <-->|"1h 轻量快检 / WebDAV"| DAV
    And["Android 定制版 (基于 0.1.3)<br/>26键左手双滑 + ↩重选 + 语音指令<br/>SenseVoice + 多模态OCR + 实时SSE"] <-->|"4h 静默同步"| DAV
    MacA <-->|"SSE 毫秒级推送"| Hub["clip-hub (零依赖 Python)<br/>SQLite 仲裁 + 15s 幂等去重"]
    MacB <-->|"SSE 毫秒级推送"| Hub
    And <-->|"键盘展开即连 SSE / 后台秒推"| Hub
    DAV <-->|"定时扫描 userdb & ai-inbox"| Cur["Linux 服务端<br/>rime-curator (模式 B)<br/>确定性双拼编码 + 快照回滚"]
    Cur <-->|"轮询 Outbox / 私聊审批"| Bot["AstrBot QQ 插件 (可选)<br/>主人私聊确认 / 忽略 / 撤回"]
```

---

## 核心特性矩阵

| 能力域 | macOS (`macos/`) | Android (`android/`) | 共享底座 / 服务端 (`rime/` & `curator/`) |
| :--- | :--- | :--- | :--- |
| **输入核心** | 雾凇小鹤双拼 (`鹤`) + 万象 LTS 366MB 语法模型；仅保留系统 ABC ↔ Fcitx5 单层切换 | 锁定默认中文，修复 Android 16 子类型劫持，密码框自动英文离开恢复中文 | 显式完整管线 `double_pinyin_flypy.custom.yaml`，三端配置零漂移 |
| **高频效率 Lua** | `/` 交互式快捷命令面板、`` ` `` 小鹤音形直筛、`[`/`]` 以词定字、`Ctrl+1~9` 截断上屏、`Tab` 音节跳跃、**`Shift+BackSpace` 一键撤回重选**、**`os*` 动态变量模板** | 完整支持全部 22+ Rime Lua 扩展；上滑数字键严格不误选候选/联想词；**上屏误选 4.5s 顶部 `↩ 重选` 胶囊一键撤回重选** | Emoji 拼音模糊搜 (`/em/`)、超级符号 (`/sym/`)、无冲突计算器 (`/=`)、时间戳/进制/色值 (`dT`)、动态模板 `os*`（`{{date}}`/`{{clipboard}}` 热重载） |
| **下一词联想** | 默认关闭保持清爽，后台仍静默学习个人词对同步给手机（`Ctrl+Shift+L` 可随时切换） | 默认开启，原生 4.33MB `predict.db` + 个人自学习，单手连续接龙最多 5 词 | `smart_predict` 按平台自动初始化；附 `make_predict_db.py` 词库构建工具 |
| **视觉与手感** | macOS 26 原生 Liquid Glass 胶囊 HUD（低版本自动降级通透毛玻璃）+ 4 套自研 WebPanel 皮肤 + 候选真彩色圆点 | Inter 纤细字体、玻璃质感键帽、**26 键左手优化双层手势**（右上角上滑数字/标点、左下角 `8.5dp` 语义矢量图标下滑 26 项快捷功能，支持灵敏度 `24–50dp` 与 4 套预设一键切换）、**Enter 键角标集成语音**（底排黄金 5 键）、数字键盘运算符上滑 `± — × ÷ ≈`、退格左滑删词/上滑清行、小鹤热区容错 | 全方向智能中英自动空格（含回车/无候选/同组词分段对称补齐）+ 数字/URL 半角标点保护 |
| **跨端远控互控** | RustDesk/ToDesk 自动切 ABC + 动态注销本机 `⌃⌥Space` 透传；受控端走底层 **TSM Port-7** 精准切中文 + `SecureEventInput` 泄露实时告警 | 远控 App 自动关闭 Preedit，本地拼完原子注入完整中文 Unicode，不截断成双拼字母 | 完整四向互控指南见 [docs/REMOTE_CONTROL.md](docs/REMOTE_CONTROL.md) |
| **AI 效率增强 & 随手查** | **极简 4 入口无痛热键**（`~/.config/fcitx5-hotkeys.conf` 3s 热重载，告别 `⌃⌥` 拧麻花）：**`⌥Space` 万能 AI & 文本指挥栏**（单字母秒选翻译/润色/命令/改语气/括号/离线 Vision OCR/上屏）、**`⌥V` 云剪贴板+截图 OCR**、**`双击 ⌃` 语音指令 & 选区口头改写**、**`双击 ⌥` 液态玻璃随手查** | **长按 `✨` / 下滑 `W` 键原生随手查浮窗**；**Enter↑ 语音指令与选区口头改写**；**云图片四选一弹窗（直发 / AI 识字 / 识字翻译 / 解读）**；`E` 键下滑 AI 纠错自动记录错词反馈；内置 SenseVoice 离线语音 | 统一对接任意 **OpenAI 兼容 API**（文本 + 多模态视觉模型）+ 可选 **MCP 知识中枢 & 联网搜索**，零硬编码密钥 |
| **跨端同步 & 云剪贴板** | WebDAV 双向同步（含 `rime_templates.txt` 与 `ai_typo_feedback.jsonl`）；SSE 实时推送 + Darwin 唤醒（`< 50ms`），支持文本/截图、**离线 Vision OCR**、重复复制与相对时间历史菜单 | 原生 WebDAV 双向同步；**键盘展开即连 SSE 长连接** + 截屏自动同步 + **隐私剪贴板防上传防线**（拦截 Android 13+ `IS_SENSITIVE`、密码管理器、密钥/Token 正则）+ 单手模式切换优先贴左（`关→左→右→关`）+ 云图直发/AI OCR | [clip-hub/](clip-hub/) SQLite WAL 单调 `seq` 仲裁 + 15s SHA-256 幂等去重 + 20s 心跳 SSE |
| **AI 词库管家** | 每小时 `auto` 轻量快检云端 `meta/revision.txt` 并上传本机错词反馈，无变更 1 秒跳过 | 每 4 小时静默同步自动合入 `ai-curator` 词库、屏蔽表、降权表并回传错词反馈 | 每晚 21:00 增量扫描：低风险自动生效 + **AI 错词反馈闭环（跨端累计纠正 ≥3 次自动软降权进 `reduce_freq_words.lua`，高频常用词受保护）** + 完整字节快照回滚；高风险推送私聊审批；支持 `ai-inbox/` 投喂文档抽词 |

---

## 目录结构

```text
.
├── rime/                  # 三端共享 Rime 配置、20+ 原创 Lua 模块、predict.db 构建工具
├── macos/                 # Fcitx5Helper.swift、fcitx5-ai-bridge、rime-sync、Karabiner 规则、WebPanel 皮肤与插件、安装脚本
├── android/               # 基于 fcitx5-android 0.1.3 的脱敏补丁、独立 Kotlin 扩展模块、自定义皮肤（LGPL-2.1）
├── clip-hub/              # 零依赖 Python 实时剪贴板仲裁与 SSE 推送服务（单调 seq + 15s 幂等去重）
├── curator/               # Linux 服务端 AI 词库管家（模式 B + SQLite 状态/快照 + HTTP API + systemd）
├── astrbot-plugin/        # 可选 AstrBot QQ 私聊审批插件（零冲突退让机制）
└── docs/                  # 三端完整使用手册、RustDesk 远控专题、SecureEventInput 排障指南
```

---

## 快速开始

### 1. Rime 共享核心（必选）
1. 先按官方方式在 macOS（[Fcitx5-macOS](https://github.com/fcitx-contrib/fcitx5-macos)）或 Android（[fcitx5-android](https://github.com/fcitx5-android/fcitx5-android)）安装基础 [雾凇拼音 `rime-ice`](https://github.com/iDvel/rime-ice)。
2. 下载 [万象 LTS 语法模型 `wanxiang-lts-zh-hans.gram`](https://github.com/amzxyz/RIME-LMDG) 放入 Rime 用户目录。
3. 将 [rime/](rime/) 下的 `*.custom.yaml`、`lua/` 复制到 Rime 用户目录，按需复制 `custom_phrase_double.example.txt` 为 `custom_phrase_double.txt`，重新部署即可。详见 [rime/README.md](rime/README.md)。

### 2. macOS 伴侣栈（推荐）
```bash
cd macos
./install.sh
```
然后编辑 `~/.config/fcitx5-suite/suite.env`（`chmod 600`）填入你的 WebDAV 与 OpenAI 兼容 API Key，并在「系统设置 → 辅助功能」勾选 `~/Applications/Fcitx5Helper.app`。详见 [macos/README.md](macos/README.md)。

### 3. Android 定制版（按需）
```bash
git clone --depth 1 --branch 0.1.3 https://github.com/fcitx5-android/fcitx5-android.git
./android/apply.sh ./fcitx5-android
```
放入 `sherpa-onnx` AAR 后执行 `./gradlew :app:assembleRelease` 即可构建。详见 [android/README.md](android/README.md)。

### 4. AI 词库管家 + QQ Bot 审批（可选）
在任意 Linux 主机或 Docker 环境部署 [curator/](curator/)，运行 `build_ref_db.py` 从 `rime-ice` 词库生成本地查重库并启用 `systemd` 定时任务；如需 QQ 私聊审批卡片，安装 [astrbot-plugin/](astrbot-plugin/)。

---

## 深入文档

- [三端全功能使用手册（含 7 天肌肉记忆路线）](docs/HANDBOOK.md)
- [多端 RustDesk / ToDesk 远控输入法穿透与 TSM Port-7 原理](docs/REMOTE_CONTROL.md)
- [macOS SecureEventInput 锁死与 Fcitx5 死锁排障指南](docs/SECURE_INPUT_TROUBLESHOOTING.md)

---

## 致谢与开源协议

本项目站在以下优秀开源项目与社区成果之上：
- [Fcitx5](https://github.com/fcitx/fcitx5) / [fcitx5-macos](https://github.com/fcitx-contrib/fcitx5-macos) / [fcitx5-android](https://github.com/fcitx5-android/fcitx5-android)
- [雾凇拼音 rime-ice](https://github.com/iDvel/rime-ice)
- [万象拼音与 LTS 语法模型 RIME-LMDG](https://github.com/amzxyz/RIME-LMDG)
- [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx) & [SenseVoice](https://github.com/FunAudioLLM/SenseVoice)
- [Karabiner-Elements](https://karabiner-elements.pqrs.org/)、[Inter Font (SIL OFL 1.1)](https://rsms.me/inter/)、[AstrBot](https://github.com/AstrBotDevs/AstrBot)

**许可证说明**：
- 仓库根目录及 `rime/`、`macos/`、`curator/`、`astrbot-plugin/`、`docs/` 采用 **[MIT License](LICENSE)**；
- `android/` 目录基于 `fcitx5-android` (`0.1.3`) 的补丁与扩展模块遵循上游 **[GNU LGPL-2.1-or-later](android/LICENSE)**。
