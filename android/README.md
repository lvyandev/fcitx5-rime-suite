# Android 定制增强模块（基于 fcitx5-android v0.1.3）

> **开源协议声明**：本目录补丁与 Kotlin 扩展基于上游 [fcitx5-android](https://github.com/fcitx5-android/fcitx5-android) (`v0.1.3`, commit `048f581`)，遵循上游 **[GNU LGPL-2.1-or-later](LICENSE)**。内置 Inter 字体（`overlay/app/src/main/res/font/`）遵循 **SIL Open Font License 1.1**。

---

## 相比上游 0.1.3 的核心增强

1. **工具栏、26 键双层手势与底排布局重构**：
   - 精简顶部工具栏为 6 枚大间距核心键（`💡 帮助与命令`、`✨ AI 助手`、`☁️ 云剪贴板`、`📋 本机剪贴板`、`↕ 光标编辑`、`... 状态菜单`），最右侧常驻「收起软键盘」按钮；
   - **26 键左手优化双层手势**（`KeyGestureConfig` + `KeyGestureSettingsFragment`）：键帽右上角标=上滑数字/标点（高频 `/`、`()`、`、` 归位左手黄金区 `S/D/G`），左下角 `8.5dp` 语义矢量图标=下滑 26 项快捷功能（随手查/AI 纠错/翻译/跨端历史 `W/E/R/T`、传图/拉云 `D/F` 均在左手热区），支持动态滑动灵敏度调节（`24–50dp` 实时生效）、4 套手势方案一键切换（左手全能 52 槽 / 左手精简流 / 经典双手 / 极净单层）及短词/图标/隐藏切换；长按弹窗换为中文+开发高频符号组；
   - **底排黄金 5 键 + Enter 集成语音指令**：移除独立语音键让空格键宽出 ~25%，蓝色 Enter 键右上角带半透明白色麦克风角标，**上滑 Enter** 启动离线语音（选中文本时口头下达改写指令原地替换；未选区支持 `记待办`/`翻译成英文`/`写个命令`/`查一下` 意图路由），**长按 Enter** 弹出快捷菜单；
   - **上屏误选 4.5s 顶部 `↩ 重选` 胶囊**：刚选错中文词时顶部自动浮现，核验光标前文字后安全退格并重喂原始小鹤双拼编码直接重选；
   - 数字键盘退格 `⌫` 上移至 `3` 右侧，左侧运算符与等号支持上滑直出 `± — × ÷ ≈`；单手模式切换优先贴左（`关 → 左 → 右 → 关`）。
2. **输入手感与防误触**：
   - 彻底拦截 `Q~P` 上滑数字及数字键盘按键误选候选词/联想词（仅 `/=`、`R`、`dT` 工具前缀放行进算式）；
   - 退格键左滑划选删词 + **退格键上滑直接静默清空当前输入框（右上角微标提示，无冗余撤销条）**；
   - 成对符号自动补全并光标回中、选区自动包裹、紧邻空括号成对退格；
   - **默认锁定中文**：屏蔽 Android 16 系统子类型回弹，密码框切英文、离开自动回中文；
   - **远控场景适配**（`CapabilityFlag.kt`）：RustDesk / ToDesk 等远控 App 自动关闭 Preedit，本地拼完原子注入完整中文 Unicode；
   - `XiaoheHitboxAssist` 小鹤双拼动态按键热区容错、`OneHandedMode` 单手缩放、`FontManager` Inter 纤细字体与自定义字重/字号调节。
3. **原生 WebDAV 三端同步 & 实时 SSE 云剪贴板**（零第三方同步 App）：
   - `NasRimeSyncManager`：每 4 小时静默双向同步 `userdb`、`custom_phrase_double.txt`、`pinned_words.dat`、`next_word_user.dat`、`rime_templates.txt`、`ai_typo_feedback.jsonl`、`cold_word_drop` 及跨端共享置顶短语 `shared/snippets.txt`；
   - `CloudClipboardManager`：对接 `clip-hub`（可选局域网直连探测 + WAN HTTPS 回退），**键盘展开即连 `GET /v1/events` SSE 长连接（5s 宽限保活）**、自动拦截 Android 13+ `IS_SENSITIVE` / 密码管理器 / 密钥 Token 敏感内容防上传、手机截屏自动秒传电脑、支持 **云图片四选一弹窗（`commitContent` 直发 / AI 多模态识字 OCR / 识字并翻译 / AI 解读截图）**。
4. **端侧离线语音 + AI 助手 + 剪贴板净化**：
   - `OfflineVoiceManager`：集成 `sherpa-onnx` SenseVoice-Small INT8 离线中英混合语音识别 + VAD 静音收尾；
   - `AiAssistManager`：对接任意 OpenAI 兼容 API（支持文本 + 多模态视觉模型 `visionModels`，提供一键润色并自动沉淀纠错反馈 `ai_typo_feedback.jsonl` / 选区语音改写 / 截图多模态 OCR 与解读 / 翻译 / 委婉 / 汇报 / 语音后处理）；
   - `OtpExtractor` 短信验证码一键提取、`UrlSanitizer` 链接追踪参数自动净化。

---

## 构建步骤

### 1. 拉取上游 0.1.3 并打入本套件补丁
```bash
git clone --depth 1 --branch 0.1.3 https://github.com/fcitx5-android/fcitx5-android.git
./android/apply.sh ./fcitx5-android
```

### 2. 下载 `sherpa-onnx` Android AAR（离线语音依赖）
从 [k2-fsa/sherpa-onnx Releases](https://github.com/k2-fsa/sherpa-onnx/releases) 下载对应版本的 Android AAR（例如 `sherpa-onnx-2.0.4.aar`），放到：
```text
fcitx5-android/app/libs/sherpa-onnx-2.0.4.aar
```

### 3. 编译并签名 APK
- **标准完整编译**（需要 Android NDK + CMake + Rust/Gettext 等上游工具链）：
  ```bash
  cd fcitx5-android
  ./gradlew :app:assembleRelease
  ```
- **快速纯 Kotlin/资源打包技巧**（仅改 Kotlin/UI 且不编译 C++ 原生库时）：可从官方发布的 `fcitx5-android-0.1.3-arm64.apk` 解压 `lib/arm64-v8a/*.so` 到 `app/src/main/jniLibs/arm64-v8a/`，再使用自有签名密钥打包。注意自签名包与官方包签名不同，需先备份数据并卸载官方版再安装（配套的 `fcitx5-android-plugin-rime` 插件可继续直接兼容）。

---

## 运行时配置（ADB / 文件管理器）

### 1. 配置 WebDAV 同步与云剪贴板
复制 `config/nas-webdav.properties.example` 并填入你的 WebDAV 地址与账号，推送到手机：
```bash
adb push nas-webdav.properties /sdcard/Android/data/org.fcitx.fcitx5.android/files/config/nas-webdav.properties
```
> 若启用了未加密的局域网 HTTP `lanUrl`，请同时按 `overlay/app/src/main/res/xml/network_security_config.xml` 中的注释放行该局域网 IP 后编译。

### 2. 配置 AI 助手（首次加载后自动移入私有目录 0600 并删除外部副本）
复制 `config/ai-gateway.properties.example` 并填入 API 信息，推送到：
```bash
adb push ai-gateway.properties /sdcard/Android/data/org.fcitx.fcitx5.android/files/config/ai-gateway.properties
```

### 3. 安装离线语音模型（SenseVoice-Small INT8）
从 [k2-fsa/sherpa-onnx ASR Models](https://github.com/k2-fsa/sherpa-onnx/releases/tag/asr-models) 下载 `sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-*.tar.bz2`，将其中的 `model.int8.onnx` 与 `tokens.txt` 放入：
```text
/sdcard/Android/data/org.fcitx.fcitx5.android/files/asr/sense-voice/
```

### 4. 导入定制主题皮肤
`themes/` 目录包含 4 套现成 JSON 皮肤（仿 iOS 极简白/深空灰、仿微信清透白/暗夜绿），可在小企鹅 App → 主题 → 导入直接使用；内置主题还新增了「晴空·浅蓝 / 晴空·深蓝」。
