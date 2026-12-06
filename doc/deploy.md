# 部署 leanweb

這份文件說明如何把 leanweb 應用（以 `examples/WebApp.lean` 的留言板為例）部署到 Linux 主機，
包含建置、環境變數、systemd、反向代理、日誌、指標與重啟流程。

## 建置

需要 Lean 4.36.0（`elan`）、Rust（`cargo`）、C 編譯器（`cc`）與 `openssl`（產生測試憑證用）。

```bash
git clone <repo> leanweb && cd leanweb
sh tls/build.sh                 # 建置 Rust rustls 與 C ABI 薄包裝
lake build webapp               # 產生 .lake/build/bin/webapp
```

建議把執行檔與前端靜態檔一起放到部署目錄：

```bash
install -Dm755 .lake/build/bin/webapp /opt/leanweb/bin/webapp
cp -r examples/webapp/public /opt/leanweb/public
```

## 環境變數

所有 `ServerConfig` 欄位都能用 `LEANWEB_*` 覆寫；命令列參數先套用，環境變數最後覆寫。
啟動時會印出生效設定（不含私鑰內容）。

| 變數 | 預設 | 說明 |
|---|---|---|
| `LEANWEB_IDLE_TIMEOUT_MS` | `30000` | HTTP 讀取閒置逾時（毫秒），0 表示不限 |
| `LEANWEB_WS_IDLE_TIMEOUT_MS` | `300000` | WebSocket 閒置逾時（毫秒），0 表示不限 |
| `LEANWEB_REQUEST_TIMEOUT_MS` | `30000` | 單一請求從第一個位元組開始的總時限（毫秒），0 表示不限 |
| `LEANWEB_SHUTDOWN_TIMEOUT_MS` | `10000` | 收到 SIGTERM 後等待既有連線結束的上限（毫秒） |
| `LEANWEB_WS_OUTBOX_LIMIT` | `256` | 每條 WebSocket 連線的輸出佇列上限（訊框數） |
| `LEANWEB_MAX_CONNECTIONS` | `1024` | 同時連線上限，超過回 503 |
| `LEANWEB_TLS_CERT_FILE` | 空 | PEM 憑證鏈（葉憑證在前） |
| `LEANWEB_TLS_KEY_FILE` | 空 | PEM 私鑰；與憑證同時設定時啟用 HTTPS/WSS |
| `LEANWEB_MESSAGES_FILE` | 空 | 留言板持久化檔案（追加式 JSON 行）；空表示只存在記憶體 |
| `LEANWEB_SESSION_SECRET` | 空 | session 簽章金鑰（hex，建議 32 位元組）；未設定時每次啟動隨機產生，重啟後所有 session 失效 |
| `LEANWEB_TRUSTED_PROXIES` | 空 | 可信代理的 IPv4 清單（逗號分隔）；只有這些代理可以設定 `X-Forwarded-For`／`-Proto` |
| `LEANWEB_RATE_LIMIT` | 空 | 限流 `capacity,refillPerSec`（例如 `60,1`＝突發 60、每秒回填 1）；未設定時不限流 |
| `LEANWEB_HSTS_MAX_AGE` | 空 | 設定時輸出 `Strict-Transport-Security: max-age=N` |
| `LEANWEB_CSP` | 空 | 設定時輸出 `Content-Security-Policy` |

若由反向代理 termination TLS（建議），不需要設定 `LEANWEB_TLS_*`。

## systemd

`/etc/systemd/system/leanweb.service`：

```ini
[Unit]
Description=leanweb guestbook
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=leanweb
Group=leanweb
WorkingDirectory=/opt/leanweb
Environment=LEANWEB_MESSAGES_FILE=/var/lib/leanweb/messages.jsonl
Environment=LEANWEB_MAX_CONNECTIONS=2048
ExecStart=/opt/leanweb/bin/webapp 8080 /opt/leanweb/public
Restart=on-failure
RestartSec=1
KillSignal=SIGTERM
# 必須大於 LEANWEB_SHUTDOWN_TIMEOUT_MS，讓排空有機會完成
TimeoutStopSec=20

# 基本隔離
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=strict
ProtectHome=true
ReadWritePaths=/var/lib/leanweb
StateDirectory=leanweb
LogsDirectory=leanweb

[Install]
WantedBy=multi-user.target
```

```bash
sudo useradd --system --home /var/lib/leanweb --shell /usr/sbin/nologin leanweb
sudo install -d -o leanweb -g leanweb /var/lib/leanweb
sudo systemctl daemon-reload
sudo systemctl enable --now leanweb
sudo systemctl status leanweb
```

`StateDirectory=leanweb` 會建立 `/var/lib/leanweb` 並處理權限；若已手動建立可移除該行。

## 反向代理

### Caddy

Caddy 會自動申請憑證並原生支援 WebSocket 與串流；SSE 需要關閉回應緩衝。

```caddyfile
example.com {
    encode zstd gzip
    reverse_proxy 127.0.0.1:8080 {
        # SSE / 長時間串流：不要緩衝
        flush_interval -1
        transport http {
            read_timeout 0
            write_timeout 0
        }
    }
}
```

### Nginx

```nginx
map $http_upgrade $connection_upgrade {
    default upgrade;
    ''      close;
}

server {
    listen 443 ssl http2;
    server_name example.com;

    ssl_certificate     /etc/letsencrypt/live/example.com/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/example.com/privkey.pem;

    client_max_body_size 1m;

    location / {
        proxy_pass http://127.0.0.1:8080;
        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_set_header X-Request-Id $request_id;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection $connection_upgrade;

        # WebSocket 與 SSE 可能長時間沒有資料
        proxy_read_timeout 3600s;
        proxy_send_timeout 3600s;
        proxy_buffering off;          # SSE 需要
    }

    location /metrics {
        # 只允許監控主機抓取
        allow 10.0.0.0/8;
        deny all;
        proxy_pass http://127.0.0.1:8080;
    }
}
```

leanweb 只信任 `LEANWEB_TRUSTED_PROXIES` 列出的代理：對端在其中時，`X-Forwarded-For`（取最右邊的
非可信位址，可抵擋客戶端偽造）與 `X-Forwarded-Proto` 才會被採用。上面的 Caddy／Nginx 範例都會覆寫
`X-Forwarded-For`，請把代理的 IP 加進環境變數（例如 Nginx 在本機：`LEANWEB_TRUSTED_PROXIES=127.0.0.1`）。
`x-request-id` 由 leanweb 沿用或產生，也可以在代理層注入（Nginx 的 `$request_id`）。

## 日誌、指標與健康檢查

- 日誌：每個 HTTP 請求輸出一行 JSON 到 stdout（`time`、`request_id`、`method`、`path`、`status`、
  `duration_ms`），由 systemd 收集到 journald：

  ```bash
  journalctl -u leanweb -f -o cat
  ```

- 指標：`GET /metrics`（Prometheus text format 0.0.4），包含
  `leanweb_requests_total`、`leanweb_responses_total{status}`、
  `leanweb_request_duration_seconds`（histogram）、`leanweb_active_connections`、
  `leanweb_websocket_clients`。注意 `/metrics` 本身也會計入請求數與延遲。

  ```yaml
  scrape_configs:
    - job_name: leanweb
      static_configs:
        - targets: ["127.0.0.1:8080"]
      metrics_path: /metrics
  ```

- 健康檢查：`GET /api/health` 回 `{"ok": true, "clients": <WebSocket 客戶端數>}`，適合給負載平衡器
  或 systemd watchdog 使用（目前不含資料庫檢查）。

## 持久化資料

設定 `LEANWEB_MESSAGES_FILE` 後，留言會以「一則一行 JSON」追加寫入；啟動時逐行還原，
最後一行若不完整會被忽略並印出警告。寫入在程序內的鎖下完成，重啟不會產生重複 id。

- 備份：檔案是追加式的，執行中直接複製通常可用（不完整的尾行會在還原時被忽略，可能少最後一則）。
  需要嚴格一致時請先 `systemctl stop leanweb` 再複製。
- 輪替：目前沒有內建輪替；資料量大時先停機，把檔案搬走後再啟動（會從空的日誌開始，id 重新從 1 起算）。
- 持久性：每次寫入會關閉檔案，但沒有 `fsync`；斷電可能遺失最後幾筆。同一個檔案不支援多程序同時寫入。
- 之後會評估改用 SQLite；`MessageStore` 介面已抽象，路由不需改動。

## 重啟流程

leanweb 收到 SIGTERM 後會停止接受新連線、等待既有連線結束（最多 `shutdownTimeoutMs`），
然後才退出。因此：

```bash
sudo systemctl restart leanweb
```

會先等舊程序排空並釋放監聽埠，再啟動新程序；這段期間（通常小於 `shutdownTimeoutMs`）服務不可用。
`TimeoutStopSec` 必須大於排空上限，否則 systemd 會 SIGKILL 舊程序。

目前舊程序在排空完成前仍佔用監聽埠，所以無法做到零停機重啟；要真正做到無 downtime，
需要等 v1.5 的自有監聽 socket（由舊程序把 fd 傳給新程序）。

## Session 金鑰

簽章 cookie 的 session 需要穩定的 `LEANWEB_SESSION_SECRET`，否則每次重啟都會讓使用者重新登入：

```bash
python3 -c "import secrets; print(secrets.token_hex(32))"
```

把輸出放進 systemd 的 `Environment=` 或 `EnvironmentFile`，不要放進 repo。輪替金鑰會讓所有現有
session 失效（使用者需重新取得 cookie）；目前不支援雙金鑰驗證期。

## 檢查清單

- [ ] `run_all.sh` 在目標平台通過（CI 已涵蓋 Ubuntu 與 macOS）
- [ ] `LEANWEB_SHUTDOWN_TIMEOUT_MS` < systemd `TimeoutStopSec`
- [ ] 反向代理設定 WebSocket Upgrade 與 SSE 不緩衝
- [ ] `/metrics` 只開放給監控網路
- [ ] 反向代理在後面時，設定 `LEANWEB_TRUSTED_PROXIES`（限流與日誌才會看到真實客戶端 IP）
- [ ] `LEANWEB_MESSAGES_FILE` 所在目錄可寫入且有備份
- [ ] 憑證更新流程：目前需重啟程序（熱載入排在 v1.5）
