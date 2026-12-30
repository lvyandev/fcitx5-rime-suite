# Rime 共享核心配置与 Lua 扩展（小鹤双拼 + 万象 LTS）

本目录是 macOS 与 Android 共享的 Rime 方案增量层，叠加在官方 [雾凇拼音 `rime-ice`](https://github.com/iDvel/rime-ice) 之上即可直接工作。

---

## 安装步骤

1. **安装雾凇拼音基础词库**：
   - macOS：`~/.local/share/fcitx5/rime/`
   - Android：`/sdcard/Android/data/org.fcitx.fcitx5.android/files/data/rime/`
2. **下载万象 LTS 语法模型**（大幅提升整句准确率，告别误纠错）：
   - 从 [amzxyz/RIME-LMDG Releases](https://github.com/amzxyz/RIME-LMDG/releases) 下载 `wanxiang-lts-zh-hans.gram`，放到 Rime 用户目录根路径。
3. **（可选）准备下一词联想库 `predict.db`**：
   - 可使用上游 `rime-predict` 词库，或用 `tools/make_predict_db.py` + `tools/build_predict.cpp` 基于 `rime-ice` 词库自行编译 3 层权重联想库。
4. **复制本目录文件到 Rime 用户目录**：
   ```bash
   cp rime/*.custom.yaml ~/.local/share/fcitx5/rime/
   cp -R rime/lua/* ~/.local/share/fcitx5/rime/lua/
   cp rime/custom_phrase_double.example.txt ~/.local/share/fcitx5/rime/custom_phrase_double.txt
   ```
5. **在 Fcitx5 触发「重新部署」**，完成后输入法简称将统一显示为 **`鹤·小鹤双拼`**。

---

## 内置 Lua 模块清单

| 模块 | 触发方式 / 作用 |
| :--- | :--- |
| `cmd_palette/` | 空闲态敲 `/` 或 `/?` 呼出紧凑横向快捷命令菜单（自动豁免 `https://`、连敲 `//` 直出斜杠），接管 `/=` 无冲突即时计算器 |
| `flypy_aux/translator.lua` | 双拼后敲 `` ` `` 实时展示全候选小鹤音形辅码，继续敲 1~2 位形码直筛单字，无命中回退部件拆字 |
| `smart_predict/` | 下一词联想个人自学习（`next_word_user.dat`）；启动时自动按平台初始化 `prediction`（Android 默认开 / macOS 默认关） |
| `super_pin/` | `Ctrl+P` 当前编码置顶 / 取消置顶（写入 `pinned_words.dat`，跨端同步） |
| `select_character.lua` | `[` / `]` 以词定字（支持选定第 1~N 候选取首/尾字，长句自动保留后续拼音） |
| `partial_commit.lua` | 候选展开时按 `Ctrl+1` ~ `Ctrl+9` 仅上屏前 N 个汉字，剩余拼音原地保留继续选词 |
| `syllable_jump.lua` | `Tab` / `Shift+Tab` 按双拼完整音节跳跃光标修改长句错字 |
| `smart_cn_en_spacer.lua` | 词内、`中→英`、`英→中`、`英→英` 4 种边界全方向自动中英空格 |
| `number_punct_processor.lua` | 数字后 `.`/`:` 与 URL 协议后 `:` 自动输出半角英文标点；`/=`、`R`、`dT` 前缀下数字键保护不误选候选 |
| `smart_ascii_translator.lua` | 驼峰、`PascalCase`、全大写、`snake_case`、文件名/域名、邮箱/URL、Unix 路径与 `--flag` 免切换直出英文 |
| `emoji_search.lua` | `/em`、`/em/关键词` 或 `oem关键词` 检索 1,796 个中英+拼音 Emoji |
| `super_symbols.lua` | `/sym` 或 `/sym/关键词` 检索箭头、数学、macOS 键位、状态标记、颜文字 |
| `dev_helper_translator.lua` | `dTnow`/`dTts`/`dTdate`/`dTtz`、时间戳解析、`dT0xff` 进制、`dT2g` 存储换算、`dT#2F6BFF` 颜色转换 |
| `random_holiday_tools.lua` | `/mima`、`/mimas` 防混淆随机密码、`/uuid7`、`/ulid`、`djr` 节假日倒计时 |
| `charset_tone_filter.lua` | `Ctrl+Shift+U` 8105 通用规范汉字降噪；`Ctrl+Shift+P` 候选带调拼音注音 |
| `super_tips.lua` | 不占候选位的辅助栏 `💡` 提示条，按 `Tab` 上屏 |
| `super_english_filter.lua` | `Ctrl+Shift+A` 英文大小写模式与轻量首字母/全大写变体派生 |
| `code_length_guard.lua` | 32 字符超长编码熔断保护，避免误触乱敲导致大模型穷举卡顿 |
| `user_dict_tag.lua` | `Ctrl+Shift+T` 为自造词打 `✦` 标，方便识别与 `Ctrl+D` 清理 |
| `commit_history/` | `dTh` 回溯最近 5 条上屏记录 |
| `typing_stats/` | `dTstat` 查看今日与本月打字量与字速统计 |

---

## 构建 `predict.db`（可选）

```bash
cd rime/tools
# 需准备 darts.h（来自 librime-predict）及基础单字表 predict-zhs.tsv
clang++ -O2 -std=c++17 build_predict.cpp -o build_predict
python3 make_predict_db.py \
  --zhs-tsv ./predict-zhs.tsv \
  --rime-dir ~/.local/share/fcitx5/rime \
  --out-db ~/.local/share/fcitx5/rime/predict.db \
  --builder ./build_predict
```
