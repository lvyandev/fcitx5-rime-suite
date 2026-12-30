# Rime AI 词库管家服务（模式 B：低风险自动生效 + 高风险审批 + 快照秒回滚）

运行在任意 Linux 主机或容器上的轻量 Python 服务（仅依赖 Python 3.10+ 标准库），定时扫描 WebDAV 上各设备上传的 Rime 用户词频、下一词联想记录以及 `ai-inbox/` 投喂文档，借助大模型自动净化脏词、沉淀个人专属词库，并保证**确定性小鹤双拼编码校验**与**全量字节级快照回滚**。

---

## 核心设计保障

1. **零双拼编码幻觉**：大模型仅输出标准无声调全拼；`flypy_codec.py` 使用与 `double_pinyin_flypy.schema.yaml` 完全一致的 `xform` 规则，并对照本地 SQLite 8105 字表与雾凇词库做**确定性全拼合法性校验 + 短码撞码检测**，任何非法音节直接丢弃。
2. **模式 B 风险分层**：
   - **低风险自动生效**：单次明显误打脏词屏蔽、单次无意义碎词联想净化、多设备/高频专属词合入独立 `sync/ai-curator/rime_ice.userdb.txt`（不篡改用户手工短语区），以及 **跨端 AI 纠错反馈闭环**（汇总各设备 `sync/<dev>/ai_typo_feedback.jsonl`，同一错词被 AI 润色累计纠正 ≥3 次自动软降权写入 `shared/cold_word_drop/reduce_freq_words.lua`，内置 `word_weight >= 30000` 高频常用词护栏）；
   - **高风险入队审批**：短码（≤4 键）或撞高频词的置顶、中频单设备新词、高频删词进入 SQLite `pending` 队列，等待人工确认或忽略（忽略后永久不再推荐）。
3. **字节级快照 + 一键撤回**：每次写回 WebDAV 前自动保存变更文件的原始字节快照；随时调用 `/v1/rollback`（或 Bot 回复「撤回」）即可无损恢复，并刷新 `meta/revision.txt` 通知各端自动同步。
4. **隐私本地脱敏**：`flypy_codec.py` 在送给大模型前自动拦截/剔除 URL、邮箱、手机号、身份证、IP、长数字、常见 API Token 与文件路径。
5. **领域文档投喂箱（`ai-inbox/`）**：将任意 `.txt`/`.md` 技术文档放入 WebDAV `RimeSync/ai-inbox/`，下次整理自动脱敏抽取专有中文词条，处理后自动归档至 `ai-inbox/processed/`。

---

## 部署步骤

### 1. 准备目录与文件
```bash
sudo mkdir -p /opt/rime-curator
sudo cp curator/*.py /opt/rime-curator/
sudo cp curator/config.env.example /opt/rime-curator/config.env
sudo chmod 600 /opt/rime-curator/config.env
# 编辑 /opt/rime-curator/config.env 填入 WebDAV 与 OpenAI 兼容 API 配置
```

### 2. 从 `rime-ice` 生成本地只读参考库 `ref/rime_ref.sqlite`
```bash
cd /opt/rime-curator
python3 build_ref_db.py \
  --cn-dicts /path/to/rime-ice/cn_dicts \
  --out /opt/rime-curator/ref/rime_ref.sqlite
```

### 3. 试跑 Dry-Run 验证
```bash
python3 /opt/rime-curator/server.py --run-once --dry-run
```

### 4. 配置 systemd 常驻与每日 21:00 定时任务
```bash
sudo cp curator/systemd/rime-curator.service.example /etc/systemd/system/rime-curator.service
sudo cp curator/systemd/rime-curator-daily.service.example /etc/systemd/system/rime-curator-daily.service
sudo cp curator/systemd/rime-curator-daily.timer.example /etc/systemd/system/rime-curator-daily.timer
sudo systemctl daemon-reload
sudo systemctl enable --now rime-curator.service rime-curator-daily.timer
```
首次启动会自动生成 Bearer Token 于 `/opt/rime-curator/state/api.token`（权限 `0600`）。

---

## HTTP API 一览（需 `Authorization: Bearer <api.token>`）

| 接口 | 方法 | 说明 |
| :--- | :--- | :--- |
| `/v1/health` | `GET` | 健康检查（免鉴权） |
| `/v1/status` | `GET` | 返回上次运行摘要、快照数与全部待审批清单 |
| `/v1/pending` | `GET` | JSON 格式待审批项列表 |
| `/v1/run` | `POST` | 立即触发一轮增量整理（`{"trigger":"api","dry_run":false,"enqueue_notice":true}`） |
| `/v1/approve` | `POST` | 批准全部或指定 1-based 编号（`{"indices":[1,2,6]}`） |
| `/v1/reject` | `POST` | 拒绝并永久加入永不推荐列表（`{"indices":[6]}`） |
| `/v1/rollback` | `POST` | 一键回滚最近一次有效快照 |
| `/v1/manual/add` | `POST` | 手动收录或置顶词条（`{"word":"词条","code":"可选双拼码"}`） |
| `/v1/manual/drop` | `POST` | 手动拉黑误打脏词（`{"word":"脏词"}`） |
| `/v1/outbox` & `/v1/outbox/ack` | `GET`/`POST` | 供外部 Bot 轮询待投递简报并回执 |
