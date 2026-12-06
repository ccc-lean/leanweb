# Changelog

## v1.5（部分完成）

### 完成

- **限流（per-IP token bucket）**：`RateLimiter`（容量＝突發上限，每秒回填），
  以用戶端 IP 為鍵（可信代理時用 `X-Forwarded-For` 解析出的 IP）。超過容量回統一格式的 429
  （`code: "rate_limited"`）並附整數秒的 `Retry-After`。`webapp` 以
  `LEANWEB_RATE_LIMIT=capacity,refillPerSec` 啟用（未設定時不限流）。
- **可信代理**：`LEANWEB_TRUSTED_PROXIES`（逗號分隔的 IPv4）。只有對端是可信代理時才採用
  `X-Forwarded-For`（由右往左找第一個非可信位址，可抵擋客戶端偽造的 XFF）與
  `X-Forwarded-Proto`。`Request.clientIp` / `Request.scheme` 是公開 API；
  `/api/health` 現在回報 `client_ip` 與 `scheme`。連線層新增 `Conn.peerAddr`（accept 時取得對端 IP），
  請求新增 `peerIp` 與 `secure` 欄位。
- **安全標頭中介層**：`securityHeaders`（`X-Content-Type-Options: nosniff` 預設開；
  `Strict-Transport-Security`、`Content-Security-Policy`、`X-Frame-Options` 可設定）。
  `webapp` 經 `LEANWEB_HSTS_MAX_AGE` 與 `LEANWEB_CSP` 啟用。

### 未完成（移到之後的版本）

- TLS 進階：SNI 多憑證、SIGHUP 熱載入憑證、客戶端憑證（mTLS）——需要 Rust/C FFI 的變更。
- 自有監聽 socket（零停機重啟）——需要自有 socket 層與 fd 傳遞。
- 安全標頭的 HSTS 目前不看請求協定（瀏覽器會忽略 HTTP 上的 HSTS；之後可依 `scheme` 條件輸出）。

### 測試

- `test_security.py`（16 項）：預設與設定的標頭、無／有可信代理時的 `client_ip`/`scheme`、
  429 與 `Retry-After`、每個 XFF 獨立的 bucket、隨時間回填、無效設定會警告。

### 相容性

- `Request` 新增 `peerIp`、`secure` 欄位（預設值），`Conn` 新增 `peerAddr`；既有建構不受影響。
- `/api/health` 的回應多了 `client_ip` 與 `scheme` 欄位（既有欄位不變）。

### 測試總計

- 本機 macOS：254 個 PASS、0 個 FAIL（v1.4 的 238 項加上 `test_security.py` 的 16 項）。
  Linux 由 GitHub Actions 驗證。

## v1.4

### 完成

- **路由群組**：`app.group "/api" fun g => ...`。群組內註冊的路由會加上前綴（可巢狀），
  群組內以 `use` 註冊的中介層只套用到這些路由（全域中介層在外層）；群組中介層不套用到 WebSocket 端點。
- **型別化參數**：`FromParam` 型別類別（`String`、`Nat`、`Int`、`Bool`、`Option α`）。
  `Ctx.requireParam` / `requireQuery`（缺少或型別錯誤回 422）、`Ctx.queryOpt` / `queryOr`；
  `Request.requireBody` 解析 JSON 主體，格式錯誤回 422。
- **統一的錯誤格式**：所有框架產生的錯誤（404、405、CORS 403、解析錯誤、500、typed params、驗證失敗）
  都是 `{"error": {"code": "...", "message": "...", "request_id": "..."}}`。
  處理器可用 `throwHttpError status code message` 拋出預期中的錯誤（自動轉成此格式）。
  404/405/預檢回應現在也會經過全域中介層（會記錄日誌與計入指標）。
- **request id 貫穿全域**：`dispatchHTTP` 統一指派／沿用 `x-request-id`，寫入 `req.requestId`、
  每個回應標頭與所有錯誤內容；structured log 與錯誤 body 的 id 必定一致。
- **OpenAPI 3.0 文件**：`openApiJson` 從路由表產生 spec（路徑參數自動轉 `{name}`），
  搭配 `RouteDoc` 補上摘要、查詢參數、request body 與回應結構；`OpenApi.ui` 提供 Swagger UI 頁面
  （CDN 載入 swagger-ui 5）。`webapp` 範例新增 `/openapi.json` 與 `/docs`。
- **簽章 cookie session 與 CSRF**：
  - `SessionConfig` + `Session.encode/load/save/clear/newPayload`：無狀態 session，
    cookie 值為 `base64url(payload).base64url(HMAC-SHA256(secret, payloadB64))`（RSA 4648 urlsafe），
    內含 `_exp`（過期）與 `_csrf`；驗證失敗或過期視同沒有 session。`HttpOnly`、`SameSite=Lax`，`Secure` 可設定。
  - `csrfProtected` 中介層：對 POST/PUT/PATCH/DELETE 要求有效 session，並比對
    `x-csrf-token` 標頭或 `_csrf` 表單欄位；無 session、無 token、token 不符分別回 403。
  - secret 由 `LEANWEB_SESSION_SECRET`（hex）提供；未設定時每次啟動隨機產生（重啟後 session 失效）並印警告。
- **SHA-256 與 HMAC-SHA256**（純 Lean，FIPS 180-4 / RFC 2104）：`CryptoTest` 以 RFC 向量自我檢查，
  不符時以非零結束。Base64 新增 URL-safe 編解碼。

### 測試

- `test_v14.py`（19 項）：統一錯誤（404/405/500 的 code、message、request_id、標頭一致性）、
  typed query 參數的 422、OpenAPI spec 結構（info、路徑、參數、request body、回應碼）、Swagger UI 頁面、群組路由。
- `test_session.py`（13 項）：cookie 屬性、以 Python `hmac` 驗證簽章、CSRF 的四種結果、
  竄改 cookie、以同一把 secret 偽造的過期 cookie、垃圾 cookie 不會 500。
- `CryptoTest`：SHA-256（3 個向量）、HMAC-SHA256（2 個向量，含超過 64 位元組的金鑰）、base64url 往返。

### 相容性（有破壞性變更）

- **錯誤回應改為 JSON**：404/405/CORS 403/500 與解析錯誤不再回純文字。只檢查狀態碼的程式不受影響；
  解析錯誤 body 或顯示 `data.error` 的前端需要改讀 `data.error.message`（範例前端已更新）。
- `Route` 建構子新增 `middlewares` 欄位；直接建構 `Route.http/.ws` 的程式需要補 `#[]`。
  `App.get/.post/...`、`App.ws`、`App.use` 的使用方式不變。
- 422 的錯誤 body 從 `{"error": "訊息"}` 改為統一格式（`error` 變成物件）。
- `webapp` 的 `/api/messages?limit=0` 維持 422；`limit>200` 仍截為 200。

### 測試總計

- 本機 macOS：238 個 PASS、0 個 FAIL（v1.3 的 206 項加上 v1.4 的 32 項）。
  Linux 由 GitHub Actions 驗證。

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

- 本機 macOS：206（v1.3） 個 PASS、0 個 FAIL（v1.2 的 188 項加上 `test_observability.py` 的 18 項）。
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

## v1.1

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
