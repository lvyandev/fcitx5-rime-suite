# AstrBot QQ 词库管家审批插件（可选）

轻量独立 [AstrBot](https://github.com/AstrBotDevs/AstrBot)（`v4.29.4+`）插件，对接 [curator/](../curator/) 服务：
- **严格仅限主人私聊**（校验 `official_owner_id` / `onebot_owner_id`），群聊完全静默；
- **轮询 Outbox 推送每日词库整理简报**（自动过滤链接与裸域名以兼容 QQ 官方 Bot 策略，优先走 OneBot `aiocqhttp`，降级走 `qq_official`，遇限流自动退避 24 小时）；
- **与其他私聊插件零冲突**：收到词库卡片 10 分钟内支持免前缀直接回复 `确认` / `确认 1 2` / `忽略 6` / `撤回`；一旦主人在私聊发出任何非词库消息，立即自动关闭裸词窗口并放行；引用其他插件消息回复 `确认` 同样无条件放行。

---

## 安装步骤

1. 将 `astrbot_plugin_rime_curator/` 整个目录复制到 AstrBot 的 `data/plugins/` 下。
2. 复制 `astrbot_plugin_rime_curator/config.example.json` 到 AstrBot 数据目录：
   ```text
   /AstrBot/data/config/rime_curator_config.json
   ```
   填写 `api_base`（你的 `rime-curator` 地址）、`api_token`（来自 `/opt/rime-curator/state/api.token`）以及你的主人 ID。
3. 重启 AstrBot 或在管理面板重载插件，私聊发送 `词库 帮助` 验证。

---

## 支持指令

| 指令 | 说明 |
| :--- | :--- |
| `词库` / `/词库` | 查看上次整理摘要与全部待审批列表 |
| `确认` / `确认 1 2` | 批准全部或指定编号（收到词库卡片 10 分钟内或引用卡片可免前缀） |
| `忽略` / `忽略 6` | 拒绝并永久不再推荐 |
| `撤回` | 一键回滚最近一次词库变更 |
| `/词库 整理` | 立即触发一轮增量整理 |
| `/词库 加词 <词> [双拼码]` | 手动收录（进 `ai-curator`）或指定双拼码置顶 |
| `/词库 删词 <词>` | 手动拉黑误打脏词 |
