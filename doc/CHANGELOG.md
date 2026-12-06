# Changelog

## v1.3

### 完成

- **持久化的 `MessageStore`**：`MessageStore.file` 以追加式 JSON 行儲存（一則一行），啟動時逐行還原，
  id 從現有最大值加一繼續。寫入與讀取在同一把 `Std.Mutex` 下進行；不完整或損壞的行會被忽略並在 stderr 警告，
  不影響其他資料。設定 `LEANWEB_MESSAGES_FILE` 即啟用，未設定時仍是記憶體實作（測試不受影響）。
- **結構化日誌**：`structuredLogging` 中介層每個 HTTP 請求輸出一行 JSON 到 stdout：
  `time`（Unix 秒）、`request_id`、`method`、`path`、`status`、`duration_ms`。
  處理器拋出例外時也會記錄 500 後再交給 `runHandler`。
- **request id**：沿用客戶端提供的 `x-request-id`，沒有或為空時產生 16 個隨機位元組（32 位十六進位）；
  一律寫入日誌與回應標頭。
- **`/metrics`（Prometheus text format 0.0.4）**：
  `leanweb_requests_total`、`leanweb_responses_total{status}`、
  `leanweb_request_duration_seconds`（histogram，毫秒桶 1–10000 加上 `+Inf`，sum 以微秒累計）、
  `leanweb_active_connections`、`leanweb_websocket_clients`。
  連線數由 `ServerConfig.onActiveConnections` 回呼更新（新增欄位，預設 `none`）；
  WebSocket 客戶端數由 `/metrics` 處理器向 `Hub` 查詢。指標端點本身也會被計入請求。
- **設定與環境變數**：`ServerConfig.fromEnv` 可用 `LEANWEB_*` 覆寫所有欄位；`serve` 啟動時印出單行生效設定。
  `demo` 與 `webapp` 都改用它（命令列先套用，環境變數最後覆寫）。
- **部署文件**：`doc/deploy.md`，含建置、環境變數表、systemd、Caddy/Nginx、日誌/指標/健康檢查、
  持久化備份與重啟流程。

### 測試

- `test_observability.py`（18 項）：request id 沿用與產生、JSON 日誌欄位、Prometheus 計數/狀態分佈/
  直方圖/`+Inf`/gauge、SIGTERM 正常退出、JSON 行持久化、重啟還原、id 續號、損壞行容錯。

### 已知限制

- WebSocket 升級請求不經過 HTTP 中介層，因此沒有結構化日誌、也不計入 HTTP 指標。
- `/metrics` 會被自己計入請求數與延遲；需在監控端理解。
- 持久化檔案沒有內建輪替；資料量大時需停機搬移。SQLite 仍在評估。
- 每次寫入會關閉檔案，但沒有 `fsync`；作業系統斷電時可能遺失最後幾筆（不會產生重複 id）。
- 同一個資料檔不支援多程序同時寫入。
- 多程序（例如 systemd socket activation 或多個 worker）尚未支援；指標是每個程序各自一份。

### 相容性

- `ServerConfig` 新增 `onActiveConnections : Option (Nat → IO Unit) := none`，既有建構不受影響。
- `demo` 的環境變數現在能覆寫所有欄位（先前只有 request/shutdown timeout）。
- `webapp` 結束時改為 `IO.Process.exit 0`，避免背景執行緒拖住程序。

### 測試總計

- 本機 macOS：206 個 PASS、0 個 FAIL（v1.2 的 188 項加上 `test_observability.py` 的 18 項）。
  Linux 由 GitHub Actions 驗證。

## v1.2

### 完成

- **請求端的 chunked 傳輸編碼**（RFC 9112 §7.1）：`Transfer-Encoding: chunked` 的主體會逐段解碼，
  支援 chunk extension（忽略內容）與 trailer（略過）。
  - 非法 chunk size、缺少 chunk 結尾的 CRLF、缺少最後的零長度 chunk：回 400。
  - 主體總量超過上限：回 413；非 `chunked` 的 `Transfer-Encoding`：回 501；
    HTTP/1.0 搭配 chunked：回 400；多個 `Transfer-Encoding` 標頭：回 400。
- **靜態檔案的 `ETag` / `304` / `Range`**：
  - 依檔案修改時間與大小產生強 ETag；`If-None-Match` 命中回 304（不讀取檔案內容）。
  - 單一 `Range: bytes=start-end / start- / -suffix` 回 206 與 `Content-Range`；
    超過檔尾會截齊；起點超出檔尾回 416（`bytes */size`）；語法錯誤或多個範圍則忽略、回完整 200。
  - `Accept-Ranges: bytes` 與 `cache-control: no-cache` 一併提供。
- **串流回應與 SSE**：`Response.streaming` 由處理器逐段呼叫 `write`，以 chunked 編碼輸出；
  `Response.sse` 提供 `text/event-stream`。串流結束後送出零長度 chunk 並關閉連線。
  `sendResponse` 會移除使用者誤加的 `content-length` / `transfer-encoding` / `connection` 標頭。
- **留言列表的游標分頁**：`GET /api/messages?limit=N&before=ID`。
  - `limit` 預設 50，範圍 1 到 200（超過會截為 200）；`limit=0`、非數字的參數回 422。
  - 回應格式改為 `{"items": [...由舊到新], "hasMore": bool, "nextBefore": id | null}`。
    **注意：這是破壞性變更**，v1.1 的回應是陣列，前端與測試已同步更新。
  - 前端：先載入最新 50 則，按鈕「載入更早的留言」沿游標往前取。
- **留言儲存的抽象介面（`MessageStore`）**：`add`、`page`、`count` 三個函式，目前是記憶體實作；換成資料庫時不需改動路由與 WebSocket。

### 測試

- `test_pagination.py`：210 則留言沿游標走完，不重複、不遺漏、順序正確；上限截斷與參數驗證（11 項）。
- `e2e_browser.py`：新增「載入更早的留言」的瀏覽器操作測試。
- `test_http_parser.py`：新增 11 個 chunked 案例（合法、extension、trailer、大寫十六進位、
  keep-alive pipelining、非法 size、缺少 CRLF、缺少結尾、超過上限、HTTP/1.0、非 chunked 的 TE）。
- `test_http.py`：新增 chunked 請求的端到端回聲測試。
- `test_static.py`：ETag/304、單一/開放/後綴 Range、越界截齊、416、語法錯誤、1 MiB 大檔（23 項）。
- `test_streaming.py`：chunked 串流輸出、SSE 事件內容與「逐段抵達」、curl 交叉驗證（8 項）。

### 修正（測試基礎設施）

- `run_all.sh` 的埠清理改為同時支援 macOS（`lsof`）與 Linux（`ss`）；過去只用 `ss`，在 macOS 上會靜默失效，舊的伺服器接手測試，導致解析器測試大量誤判。
- 啟動伺服器前會確認埠可用，仍被佔用就中止並提示，不再讓舊程序悄悄接手。
- 修正編譯警告（未使用的 `acceptor` 變數）。

### 文件與 CI

- `doc/adr/0001-http-parser.md`：`Std.Http` H1 解析元件的評估與決定（保留自行實作，
  原因包含 `Std` API 未穩定、`Reader` 狀態機的整合成本、自訂 method 與 obs-text 標頭的行為差異）。
- `.github/workflows/ci.yml`：Ubuntu 與 macOS 兩個 job，快取 elan/Lean 工具鏈與 `tls/target`，
  安裝 Rust、Python `websockets` 後執行 `tests/run_all.sh`。
- `run_all.sh` 現在會啟動一個獨立埠的 webapp，用暫存目錄的大/小檔執行靜態檔案測試。

### 待辦（v1.2 其餘項目）

- 優雅關閉時先關閉監聽埠（需等 v1.5 的自有 socket）。

### 相容性

- `serveFile` 保留原簽名；新增 `serveFileConditional`（需要請求標頭才能處理 ETag/Range）。
  `App.static` 與範例已改用後者，靜態路由現在會自動支援 304 與 Range。
- `Response` 新增 `stream` 欄位（預設 `none`），既有程式碼不受影響。
- 靜態檔案回應現在會多出 `etag` 與 `accept-ranges` 標頭；內容相同。

### 測試總計

- 本機 macOS：188 個 PASS、0 個 FAIL（含 33 個解析器案例、23 個靜態檔案、
  8 個串流、41 個 ClientTest）。Linux 由 GitHub Actions 驗證。

## v1.1（開發中）

v1.1 的目標是補上 v1.0 中影響上線的缺陷，並讓每項改動都有對應的測試。

### 新增

- **每連線的 WebSocket 輸出佇列（`Outbox`）**：所有寫入先進有界佇列，由專屬的 writer 執行緒送出。
  - 廣播只做佇列操作，不再在鎖內寫 socket。
  - 佇列滿（預設 256 個訊框，`wsOutboxLimit`）即斷開該慢客戶端，不會拖住其他人。
- **HTTP 請求解析的安全強化**（拒絕時回對應狀態碼）：
  - 拒絕裸 LF、obs-fold（續行）、缺冒號的標頭行、標頭名稱含非法字元、標頭值含控制字元。
  - 同時出現 `Content-Length` 與 `Transfer-Encoding` 回 400（request smuggling 的典型來源）；`Transfer-Encoding` 單獨出現回 501（請求端的 chunked 尚未支援）。
  - `Content-Length` 只接受純數字，重複出現時值必須相同。
  - HTTP/1.1 必須恰好一個 `Host`；標頭數上限 100（超過回 431）；超過主體上限回 413；未知版本回 505。
- **`deriving ToJson, FromJson` 的型別轉換**：`Response.jsonOf`、`Request.bodyAs`。
- **CORS**：`App.cors origins`，自動處理預檢（OPTIONS，回 204），並在回應加上 `Access-Control-Allow-Origin`。來源不在白名單時不回 CORS 標頭；預檢來源不允許回 403。
- **整個請求的總時限**（`requestTimeoutMs`，預設 30 秒）：計時從請求的第一個位元組開始，keep-alive 的閒置等待只受閒置逾時限制。
- **優雅關閉**：收到 SIGTERM / SIGINT 後停止接受新連線，等既有連線結束（最多 `shutdownTimeoutMs`，預設 10 秒），然後退出。

### 修正

- **TLS session 的執行緒安全**：writer 與 reader 同時操作 Rust 的 TLS session 會產生資料競爭，現在所有 TLS 操作都在同一把鎖下進行。
- **accept 的競爭問題**：早期的 accept/計時器 race 會取消 accept，可能丟掉剛接受的連線。改為專用執行緒阻塞接受，主執行緒只輪詢停止旗標。

### 測試

- `test_http_parser.py`：21 個原始位元組案例（走私、標頭格式、請求行），全部通過。
- `test_slow_client.py`：快客戶端在 15000 則廣播中收到全部且順序正確；不讀取的慢客戶端被斷開。
- `test_cors.py`：白名單、預檢、不允許的來源。
- `test_lifecycle.py`：慢速請求在總時限內被關閉；SIGTERM 後排空既有連線並以 0 退出。
- `ClientTest`：新增萬用字元路由、路徑安全、MIME、表單解析等單元測試（41 項）。
- `run_all.sh`：142 個 PASS；每個伺服器測試使用獨立的埠，啟動前清理殘留程序。

### 已知限制與注意事項

- 優雅關閉期間，監聽埠仍被佔用，直到排空完成或逾時。
- 留言板的 `GET /api/messages` 沒有分頁；在大量資料下會很慢（已在測試中發現，列為 v1.2 待辦）。
- 尚未評估改用 `Std.Http` 的 H1 解析元件；目前仍使用自行實作的解析器，並以測試涵蓋上述規則。
- 請求端的 chunked 傳輸編碼尚未支援（回 501）。

### 相容性

- 公開 API 有新增欄位（`ServerConfig.requestTimeoutMs`、`shutdownTimeoutMs`、`wsOutboxLimit`），預設值保持與 v1.0 行為接近。
- `WSConn.handshake` 多了一個 `Outbox` 參數；一般應用只使用 `App.ws`，不受影響。
