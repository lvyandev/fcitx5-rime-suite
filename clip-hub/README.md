# Real-Time Cross-Device Clipboard Hub (`clip-hub`)

零外部依赖的轻量 Python 3 实时跨端剪贴板仲裁与 SSE 推送服务，解决纯 WebDAV 静态文件桶在大并发/远控/移动端场景下的三大痛点：

1. **单调递增 `seq` 原子仲裁**：所有复制记录按 SQLite WAL 自增 `seq` 严格排序，彻底消灭跨设备时钟偏差与旧剪贴板反向覆盖；
2. **服务端 15 秒 SHA-256 幂等去重**：即使两台 Mac 经 RustDesk 同时推送同一条文本/图片，服务端自动合并为同一 `seq` 不重复入库、不二次广播；同时支持 `A → B → A` 任意重复复制 100% 正常同步；
3. **SSE 实时推送（`< 50ms` 延迟）**：macOS 端通过长连接 `GET /v1/events` + Darwin `notify_post` 毫秒级唤醒，空闲期零轮询流量，20 秒心跳自动检测断链重连。

---

## 快速部署

```bash
sudo mkdir -p /opt/clip-hub
sudo cp clip-hub/server.py /opt/clip-hub/
sudo cp clip-hub/config.env.example /opt/clip-hub/config.env
sudo chmod 600 /opt/clip-hub/config.env
# 编辑 /opt/clip-hub/config.env 设置凭据

sudo cp clip-hub/systemd/clip-hub.service.example /etc/systemd/system/clip-hub.service
sudo systemctl daemon-reload
sudo systemctl enable --now clip-hub.service
curl -fsS http://127.0.0.1:18924/v1/health
```

### Nginx / OpenResty 公网 HTTPS 反代配置（支持 SSE）

```nginx
location ^~ /RimeSync/clip-api/ {
    proxy_pass http://127.0.0.1:18924/;
    proxy_http_version 1.1;
    proxy_set_header Host $http_host;
    proxy_set_header X-Real-IP $remote_addr;
    proxy_set_header Connection "";
    proxy_request_buffering off;
    proxy_buffering off;
    proxy_cache off;
    client_max_body_size 12m;
    proxy_read_timeout 3600s;
}
```
