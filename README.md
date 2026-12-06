# leanweb

[![CI](https://github.com/ccc-lean/leanweb/actions/workflows/ci.yml/badge.svg)](https://github.com/ccc-lean/leanweb/actions/workflows/ci.yml)

以 Lean 4 撰寫的 Web 框架，分為兩部分：

- **server**（`LeanWeb.App`、`LeanWeb.Web.*`）：HTTP/1.1、WebSocket（RFC 6455），以及 HTTPS/WSS。
- **client**（`LeanWeb.Client.*`）：HTTP 請求與爬蟲，支援 HTTPS。

TLS 由 Rust 的 [rustls](https://github.com/rustls/rustls) 處理（位於 `tls/`），其餘部分（HTTP、WebSocket、路由、爬蟲、SHA-1、Base64）都是 Lean。

- 工具鏈：Lean **4.36.0**（`lean-toolchain`），另需 **Rust（cargo）** 與 **cc** 來建置 TLS 後端
- 傳輸層：`Std.Async.TCP`（標準函式庫）
- TLS：Rust `rustls` 0.23（ring 提供者），經 C ABI 呼叫
- 其餘自行實作：SHA-1、Base64、HTTP/1.1 解析與序列化、WebSocket 框架與握手、路由、中介層、爬蟲

## 快速開始

```bash
sh tls/build.sh               # 先建置 TLS 後端（Rust + C 薄包裝）
lake build demo crawl clienttest cryptotest
./.lake/build/bin/demo 8080   # HTTP 伺服器（預設監聽 127.0.0.1）
```

`tls/build.sh` 會執行 `cargo build --release` 並產生 `tls/build/libleanweb_tls_shim.a`。之後若修改了 Rust 程式碼，請重新執行它，它會刪除舊的可執行檔，讓 Lake 重新連結。

瀏覽 http://127.0.0.1:8080/ 可以看到 WebSocket 回顯範例頁面。

## 伺服器設定（逾時、連線上限、HTTPS）

```lean
def main : IO Unit :=
  app.run 8443 { idleTimeoutMs := 30000,     -- HTTP 讀取閒置逾時（毫秒）
                 wsIdleTimeoutMs := 300000,  -- WebSocket 閒置逾時（毫秒）
                 maxConnections := 1024,     -- 同時連線上限，超過回 503
                 tlsCertFile := "chain.pem", -- PEM 憑證鏈（葉憑證在前，CA 在後）
                 tlsKeyFile := "key.pem" }   -- PEM 私鑰；兩者都設定時啟用 HTTPS/WSS
```

示範程式：`./.lake/build/bin/demo 8443 30000 1024 300000 chain.pem key.pem`。

- 閒置逾時：每次讀取都有上限。連線閒置超過時間、或只送了一半的請求，會被關閉。WebSocket 每收到一次資料就重設計時，持續活動的連線不會被中斷。
- 連線上限：超過時新連線立即收到 `503 Service Unavailable` 並關閉，不會佔用處理資源。
- 每條連線在獨立的 OS 執行緒（`Task.Priority.dedicated`）中執行，避免阻塞的讀取把工作池耗盡。
- 逾時是用 `Async.race` 讓讀取與計時器在同一個非同步 runtime 中競爭，輸掉的讀取會被取消。早期版本用 OS 執行緒加計時器，逾時後阻塞的讀取無法結束，會讓程序無法退出。

示範程式的參數：`lake exe demo [連接埠] [HTTP 閒置 ms] [最大連線數] [WebSocket 閒置 ms]`。

所有欄位也能用環境變數覆寫（命令列先套用、環境變數最後覆寫）：`LEANWEB_IDLE_TIMEOUT_MS`、
`LEANWEB_WS_IDLE_TIMEOUT_MS`、`LEANWEB_REQUEST_TIMEOUT_MS`、`LEANWEB_SHUTDOWN_TIMEOUT_MS`、
`LEANWEB_WS_OUTBOX_LIMIT`、`LEANWEB_MAX_CONNECTIONS`、`LEANWEB_TLS_CERT_FILE`、`LEANWEB_TLS_KEY_FILE`；
`webapp` 另外支援 `LEANWEB_MESSAGES_FILE`（持久化）、`LEANWEB_SESSION_SECRET`（session 簽章金鑰，hex）、
`LEANWEB_TRUSTED_PROXIES`（可信代理）、`LEANWEB_RATE_LIMIT`（`capacity,refillPerSec`）、
`LEANWEB_HSTS_MAX_AGE` 與 `LEANWEB_CSP`（安全標頭）。
應用程式可用 `ServerConfig.fromEnv base` 取得合併後的設定；`App.run` 啟動時會印出生效設定。
完整的部署範例（systemd、Caddy、Nginx）見 [`doc/deploy.md`](doc/deploy.md)。

## 可觀測性

```lean
let metrics ← Metrics.new
let config : ServerConfig := {
  (← ServerConfig.fromEnv {}) with
  onActiveConnections := some metrics.setActiveConnections }
-- 在路由中：
|>.get "/metrics" (fun _ => do
    let ws ← hub.size
    let body ← Metrics.renderPrometheus metrics ws
    return Response.bytes body.toUTF8 "text/plain; version=0.0.4; charset=utf-8")
```

- `structuredLogging (some metrics)` 是中介層：指派／沿用 `x-request-id`、輸出 JSON 日誌、記錄指標，
  並把 request id 寫進回應標頭。`structuredLogging none` 只做日誌與 request id。
- `/metrics` 是應用自己掛的路由（框架不強制）；`webapp` 範例已提供，並以 `Hub.size` 填入 WebSocket 客戶端數。
- WebSocket 升級請求不經過 HTTP 中介層，因此不計入 HTTP 指標，也沒有該行日誌。

## v1.5 新增與變更（部分）

- **限流**：per-IP token bucket（`LEANWEB_RATE_LIMIT=capacity,refillPerSec`），超過回 429 ＋ `Retry-After`。
- **可信代理**：`LEANWEB_TRUSTED_PROXIES=ip1,ip2`；只有可信代理的 `X-Forwarded-For`／`X-Forwarded-Proto`
  會被採用（`Request.clientIp` / `Request.scheme`）。
- **安全標頭**：`securityHeaders` 中介層（nosniff 預設開；HSTS／CSP／X-Frame-Options 可設定）。
- TLS 進階（SNI／熱載入／mTLS）與自有監聽 socket 尚未完成，見 `doc/roadmap.md`。

## v1.4 新增與變更

- **路由群組**：`app.group "/api" fun g => ...`，前綴可巢狀，群組內的 `use` 只套用到群組內的路由。
- **型別化參數**：`c.requireQuery Nat "limit"`、`c.queryOpt Nat "before"`、`req.requireBody MyType`；
  缺少或型別錯誤自動回 422（`FromParam` 支援 `String`/`Nat`/`Int`/`Bool`/`Option α`）。
- **統一錯誤格式**：所有框架錯誤回 `{"error": {"code", "message", "request_id"}}`；
  處理器以 `throwHttpError 422 "invalid_input" "..."` 拋出。
- **OpenAPI**：`openApiJson` 從路由表產生 3.0.3 spec，`OpenApi.ui` 提供 Swagger UI 頁面
  （`/openapi.json`、`/docs` 已在 `webapp` 範例示範）。
- **session 與 CSRF**：`Session` 簽章 cookie（HMAC-SHA256）＋ `csrfProtected` 中介層；
  secret 由 `LEANWEB_SESSION_SECRET`（hex）設定。
- **破壞性變更**：錯誤回應改為 JSON（見 `CHANGELOG.md`）。

## v1.3 新增與變更

- **持久化留言**：設定 `LEANWEB_MESSAGES_FILE` 後，留言以追加式 JSON 行保存，重啟後自動還原、id 續號。
- **結構化日誌與 request id**：每個 HTTP 請求輸出一行 JSON（`time`、`request_id`、`method`、`path`、
  `status`、`duration_ms`）；沿用或產生 `x-request-id` 並寫回回應。
- **Prometheus 指標**：`GET /metrics` 提供請求數、狀態碼分佈、延遲直方圖、目前連線數與 WebSocket 客戶端數。
- **環境變數設定**：`ServerConfig.fromEnv` 讓所有欄位都能用 `LEANWEB_*` 覆寫，啟動時印出生效設定。
- **部署文件**：`doc/deploy.md`（systemd、Caddy/Nginx、日誌、指標、備份與重啟流程）。

## v1.2 新增與變更

- **請求端 chunked**：`Transfer-Encoding: chunked` 的主體會逐段解碼，支援 chunk extension 與 trailer。
  非法 chunk size、缺少結尾、超過上限分別回 400 / 413；非 chunked 的 TE 回 501。
- **靜態檔案 ETag / 304 / Range**：`App.static` 現在自動處理 `If-None-Match` 與單一 `Range`。
- **串流回應與 SSE**：`Response.streaming` / `Response.sse`（見下方）。
- **ADR**：`doc/adr/0001-http-parser.md` 記錄 `Std.Http` 解析器的評估結果（保留自製解析器）。

## v1.1 新增與變更

- **HTTP 解析的嚴格模式**：不合規的請求會得到對應的狀態碼（400、413、431、501、505），詳見 `CHANGELOG.md`。
- **CORS**：`App.empty |>.cors #["https://app.example"]`，預檢自動回 204。
- **請求總時限**：`ServerConfig.requestTimeoutMs`（預設 30 秒），從第一個位元組開始計時。
- **優雅關閉**：SIGTERM / SIGINT 後排空既有連線，最多等 `shutdownTimeoutMs`（預設 10 秒）。
- **WebSocket 輸出佇列**：每條連線有界佇列（`wsOutboxLimit`，預設 256），慢客戶端會被斷開。
- **型別轉換**：`deriving ToJson, FromJson`，搭配 `Response.jsonOf` 與 `Request.bodyAs`。

## 靜態檔案

```lean
let app := App.empty |>.static "/static" "public"   -- /static/*path 對應到磁碟上的 public/
```

- 依副檔名決定 Content-Type（html、css、js、json、常見圖片與字型等，未知者為 `application/octet-stream`）。
- 目錄對應 `index.html`（例如 `/static/` 或 `/static/docs/`）。
- 安全性：拒絕含 `..` 的路徑（403）、拒絕反斜線與 NUL；不存在的檔案回 404。
- 萬用字元路由 `*name` 可擷取剩餘所有路徑段，例如 `/files/*path` 的 `path` 為 `a/b/c.txt`。
- 條件請求與範圍：提供 `ETag`、`Accept-Ranges`；`If-None-Match` 命中回 304，
  單一 `Range: bytes=` 回 206（越界截齊、無法滿足回 416）。
- 目前只支援 `GET`（`HEAD` 會回 405）。

## 串流回應與 SSE

```lean
-- 分段輸出（以 chunked 編碼送出，結束後關閉連線）
|>.get "/stream" (fun _ => pure (Response.streaming fun w => do
    w.write "hello ".toUTF8
    w.write "world".toUTF8))

-- Server-Sent Events：每個事件是 `data: ...\n\n`
|>.get "/events" (fun _ => pure (Response.sse fun w => do
    for i in [0:10] do
      w.write s!"data: tick {i}\n\n".toUTF8
      IO.sleep 1000))
```

- `ResponseWriter.write` 會立即把該段資料送出；`flush` 目前是 no-op（socket 寫入即生效），保留給之後的緩衝實作。
- 串流回應固定使用 `connection: close`，由伺服器加上 `transfer-encoding: chunked`；
  使用者提供的 `content-length` / `transfer-encoding` / `connection` 會被忽略。
- 若處理器在串流中途拋出例外，連線會直接關閉，客戶端會看到不完整的主體。

## 表單與 JSON

- `req.formParams` / `req.formParam? "name"`：解析 `application/x-www-form-urlencoded`（HTML 表單預設編碼）。
- `Response.redirect "/path"`：303 See Other，用於表單送出後的 PRG（Post/Redirect/Get）模式。
- `Response.json j status`、`req.json?`：使用 Lean 內建的 `Lean.Data.Json`。

## WebSocket 廣播（Hub）

```lean
let hub ← Hub.new
-- 在 WebSocket 端點中：
let id ← hub.join ws        -- 加入，回傳 id
... hub.leave id            -- 離開（請放在 finally 中）
hub.broadcast "text"        -- 寫入所有連線；寫入失敗的連線會被自動移除
```

所有寫入都在同一把 `Std.Mutex` 下進行，避免不同執行緒的訊框交錯。廣播會包含發送者自己。

## 寫一個應用

```lean
import LeanWeb
open LeanWeb

def app : App :=
  App.empty
  |>.get "/hello/:name" (fun c => pure (Response.text s!"hello, {(c.param? "name").getD "?"}!"))
  |>.post "/echo" (fun c => pure (Response.bytes c.req.body))
  |>.ws "/ws" (fun _ ws => echoLoop ws)

def main : IO Unit := app.run 8080
```

- 路由：`get`、`post`、`put`、`delete`，路徑可用 `:參數`。未匹配回 404，路徑存在但方法不符回 405 並附 `Allow`。
- 請求：`req.method`、`req.path`、`req.query`、`req.header? name`（標頭名稱小寫）、`req.queryParam? name`（已做 URL 解碼）、`req.body`。
- 回應：`Response.text`、`Response.html`、`Response.bytes`，可用 `withHeader` 加標頭。
- WebSocket：`ws.recv` 取得下一則訊息（`WSMessage.text` / `WSMessage.binary`，已合併分片、自動回應 ping、關閉時回應 close），`ws.sendText`、`ws.sendBinary`、`ws.ping`、`ws.close`。
- 中介層：`app.use (fun next ctx => do ...)`，先註冊者在外層。

## 目錄結構

```
LeanWeb/
├── Util.lean              字串工具、findSeq、URL 解碼
├── Crypto/SHA1.lean       SHA-1（FIPS 180-4）
├── Crypto/SHA256.lean     SHA-256 與 HMAC-SHA256
├── Crypto/Base64.lean     Base64 與 base64url
├── Web/Net.lean           Std.Async.TCP 封裝、accept 迴圈、逾時讀取、連線上限、帶緩衝的串流讀取器
├── Web/Http.lean          HTTP/1.1 請求解析、Response 與序列化、chunked、keep-alive
├── Web/WebSocket.lean     握手、訊框讀寫（遮罩、16/64 位元長度）、分片、控制訊框
├── Web/Static.lean        靜態檔案、ETag/304、Range
├── Web/Hub.lean           WebSocket 廣播中心
├── Web/Observability.lean request id、JSON 日誌、Prometheus 指標
├── Web/Params.lean        型別化 path/query 參數（FromParam）
├── Web/Session.lean       簽章 cookie session 與 CSRF
├── Web/OpenApi.lean       OpenAPI spec 產生器與 Swagger UI
└── App.lean               路由（含群組）、中介層、HTTP 分派、連線處理（HTTP ↔ WebSocket 升級）
examples/Demo.lean         範例應用
examples/WebApp.lean       留言板範例（持久化、metrics、WebSocket）
doc/                       CHANGELOG、roadmap、ADR、部署文件
tests/                     測試（見下方）
```

## Client：發出請求與爬蟲

```lean
import LeanWeb
open LeanWeb LeanWeb.Client

-- 簡單的 GET
let reply ← get "http://example.com/a?x=1"
IO.println s!"{reply.status} {reply.url.toString}"   -- url 是跟隨重新導向後的最終網址
IO.println reply.text

-- 任意方法與主體
let r ← request "PUT" "http://api.local/items/1" { headers := #[("authorization", "Bearer t")] } "{}".toUTF8

-- 選項
let opts : Options := { timeoutMs := 5000, maxRedirects := 5, maxBytes := 1000000,
                        userAgent := "mybot/1.0", headers := #[("accept", "text/html")] }
```

- 重新導向：自動跟隨 301、302、303、307、308（303 與 301/302 的 POST 改為 GET），上限 `maxRedirects`。相對 `Location` 會依目前網址解析。
- 逾時：`timeoutMs` 同時套用於連線與每次讀取。
- 回應大小：超過 `maxBytes` 會拋出錯誤。
- 支援 `Content-Length`、`chunked` 傳輸編碼，以及讀到連線關閉為止的回應。
- HTTPS：`https://` 由 rustls 處理，預設信任內建的 Mozilla 根憑證（`webpki-roots`）。要信任私有 CA 時，設定 `caFile := "/path/ca.pem"`。憑證會被完整驗證（含主機名稱）。

### 爬蟲

```lean
let seed := (Url.parse "http://127.0.0.1:8080/page/1").toOption.get!
let pages ← crawl seed (maxPages := 50) {} (sameHost := true) (delayMs := 200)
  (fun p => IO.println s!"{p.status} {p.url}")
```

- `crawl`：廣度優先（BFS），每頁之間等待 `delayMs`。只追蹤 `text/html` 的 200 回應中的 `href` 連結，並去掉 `#fragment`。`sameHost := true` 時只追蹤與種子相同的 scheme、host、port。
- `extractHrefs html`：擷取 `href` 屬性（大小寫不敏感、單引號或雙引號或無引號、`&amp;` 反轉）。
- 命令列工具：`lake exe crawl <起始網址> [最多頁數] [每頁延遲ms] [是否限同主機 1/0]`

## 範例：留言板（完整的 Web 應用）

`examples/WebApp.lean` 與 `examples/webapp/public/` 示範前後端通訊的完整流程：

| 功能 | 路徑 | 說明 |
|---|---|---|
| 靜態前端 | `GET /`、`GET /static/*` | `index.html`、`app.js`、`style.css` |
| fetch（JSON） | `GET/POST /api/messages` | 讀取列表；以 JSON 送出（201 或 422） |
| HTML 表單 | `POST /guestbook` | 一般 urlencoded 表單，成功後 303 回到頁面，不需 JavaScript |
| WebSocket | `/ws` | 連線後收到 `hello`；任何新訊息（REST、表單或 WebSocket）都會即時推播給所有客戶端；客戶端可用 WebSocket 聊天 |
| 健康檢查 | `GET /api/health` | 回傳目前的 WebSocket 客戶端數 |
| 指標 | `GET /metrics` | Prometheus text format；請求數、狀態碼、延遲直方圖、連線數與 WebSocket 客戶端數 |
| API 文件 | `GET /openapi.json`、`GET /docs` | OpenAPI 3.0 spec 與 Swagger UI |
| Session 示範 | `GET /api/session`、`POST /api/session/protected` | 簽章 cookie session；修改請求需要 `x-csrf-token`（CSRF） |

前端 `app.js` 同時使用三種機制：fetch 載入與送出資料、WebSocket 即時接收推播（斷線後指數退避重連）、HTML 表單作為無 JavaScript 的備援。

```bash
./.lake/build/bin/webapp 8080                # 開啟 http://127.0.0.1:8080/
./.lake/build/bin/webapp 8443 examples/webapp/public chain.pem key.pem   # HTTPS/WSS

# 持久化留言（重啟後還在）；所有 LEANWEB_* 設定同樣適用
LEANWEB_MESSAGES_FILE=/var/lib/leanweb/messages.jsonl ./.lake/build/bin/webapp 8080
```

每個請求會輸出一行 JSON 日誌；`GET /metrics` 可直接用 Prometheus 抓取。部署細節見 [`doc/deploy.md`](doc/deploy.md)。

## 測試

```bash
sh tests/run_all.sh
```

需要 Rust（cargo）、cc、`pip install websockets` 與 `openssl`；瀏覽器端到端測試另需 `pip install playwright` 與 `playwright install chromium`（沒有時會跳過並提示）。

## CI/CD

| Workflow | 觸發 | 內容 |
|---|---|---|
| `ci.yml` | push 到 main、所有 PR | Ubuntu 與 macOS 各跑一次 `run_all.sh`（建置 TLS、Lean、全套測試） |
| `release.yml` | push `v*` tag | 兩個平台建置 demo／crawl／webapp，煙霧測試（啟動伺服器、curl 驗證回應），打包 `leanweb-<版本>-<OS>-<架構>.tar.gz`（含執行檔、留言板前端、部署文件）與 SHA256SUMS，發布到 GitHub Release |

發布流程：

```bash
git tag v1.5 && git push origin v1.5   # 之後由 release.yml 自動建置與發布
```

原始的 GitHub Actions（`.github/workflows/ci.yml`）會在 `ubuntu-latest` 與 `macos-latest` 各跑一次 `run_all.sh`，避免「只在某一平台通過」的問題。目前本機 macOS 的總計是 **254 PASS / 0 FAIL**。腳本依序執行：

| 測試 | 內容 | 結果 |
|---|---|---|
| `CryptoTest` | SHA-1 與 Base64 與 Python `hashlib`/`base64` 的結果逐一比對 | 全部一致 |
| `test_http.py` | 路由、參數、404/405、1 MB POST、chunked 請求回聲、keep-alive pipelining、格式錯誤回 400、HTTP/1.0、URL 解碼 | 11/11 |
| `test_http_parser.py` | 原始位元組的安全案例：走私、標頭格式、請求行、chunked（合法/非法/上限） | 33/33 |
| `test_static.py` | 靜態檔案 ETag/304、Range/206/416、1 MiB 大檔與邊界 | 23/23 |
| `test_streaming.py` | chunked 串流輸出、SSE 事件內容與逐段抵達、curl 交叉驗證 | 8/8 |
| `test_ws.py` | 握手（由 `websockets` 驗證 Accept 值）、文字/二進位回顯、126 與 127 長度訊框（200 KB）、50 則依序訊息、ping/pong、關閉、20 個並行連線、未知路徑拒絕 | 9/9 |
| `test_tls.py` | 原生 TLS：以真正的 CA 驗證的 HTTPS、WSS 10 則訊息、300KB 的 HTTPS POST、未信任的憑證被拒絕 | 4/4 |
| `ClientTest` | 單元測試（URL、相對連結、chunked 解碼、回應解析、href 擷取、萬用字元路由、路徑安全、MIME、表單解析），以及對 `chunked_server.py` 的即時測試（chunked、重新導向、POST、無長度、迴圈上限、逾時、大小上限），以及原生 TLS 的 HTTPS | 41/41 |
| `test_webapp.py` | 留言板：靜態檔案與 MIME、404、路徑穿越防護、REST 的 201/422、表單 303、WebSocket hello、REST 寫入的廣播、WebSocket 聊天、客戶端計數 | 18/18 |
| `e2e_browser.py` | 無頭 Chromium（Playwright）：WebSocket 連線狀態、fetch 送出後即時推播、HTML 表單 PRG、第二個分頁載入既有訊息、雙分頁即時聊天、無 JavaScript 錯誤 | 8/8 |
| `test_slow_client.py` | 快客戶端收完 15000 則廣播，慢客戶端因輸出佇列滿被斷開 | 3/3 |
| `test_cors.py` | CORS 白名單、預檢 204、不允許的來源 403 與不回 ACAO | 6/6 |
| `test_pagination.py` | 游標分頁走完 210 則、不重複不遺漏、上限截斷與參數驗證 | 11/11 |
| `test_observability.py` | request id 沿用與產生、JSON 日誌、Prometheus 指標、持久化與重啟還原、損壞行容錯 | 18/18 |
| `test_v14.py` | 統一錯誤格式（404/405/500 與 request id 一致性）、typed 參數 422、OpenAPI spec 與 Swagger UI、路由群組 | 19/19 |
| `test_session.py` | session cookie 屬性、HMAC 簽章驗證、CSRF 四種結果、竄改／偽造過期／垃圾 cookie | 13/13 |
| `test_security.py` | 安全標頭（預設／設定）、可信代理的 client_ip／scheme、429 與 Retry-After、XFF 獨立 bucket、回填 | 16/16 |
| `test_lifecycle.py` | 慢速請求被總時限關閉、SIGTERM 排空、排空期間新連線回 503、程序以 0 退出 | 6/6 |
| `test_crawl.py` | 爬蟲端到端：頁數上限、BFS 順序、同源限制、片段去除、無重複 | 8/8 |
| `test_limits.py` | 閒置連線與只送一半的請求會在逾時後關閉、正常 keep-alive 不受影響、連線上限回 503、釋放名額後可再連線、WebSocket 閒置關閉、持續活動的 WebSocket 不中斷 | 7/7 |

## TLS 的實作與限制

TLS 由 Rust 的 rustls 處理，Lean 只負責網路 I/O。設計採用 sans-IO：

- Rust（`tls/src/lib.rs`）只處理位元組：`feed`（餵入密文）、`take_outgoing`（取出待送密文）、`write_plain`（加密）、`take_plain`（取出明文）。它不開 socket，也不開執行緒。
- C 薄包裝（`tls/c/leanweb_tls.c`）把 Lean 的 `String`、`ByteArray`、`IO` 結果轉成 C ABI。
- Lean（`LeanWeb/Tls/Ffi.lean`、`LeanWeb/Web/Net.lean`）用 `Std.Async.TCP` 收發，並在 `Conn` 的 `send` 與 `recvTimeout` 中透明地加解密。

限制：
- 伺服器憑證必須是 PEM 格式，並且要提供完整的憑證鏈（葉憑證在前）。
- 只提供伺服器端的單向 TLS，沒有客戶端憑證驗證（mTLS）。
- 沒有 OCSP / CRL 檢查，也沒有 ALPN（因此不支援 HTTP/2）。
- 憑證熱更新需要重新啟動伺服器。
- 測試用憑證請用 `tests/make_test_certs.sh` 產生，它會建立 CA 並由 CA 簽發含 SAN 的伺服器憑證。

## 關於 `Std.Http`

4.36 的標準函式庫有 `Std.Http`，但它的伺服器 API（`Std.Http.Server.serve`）只提供「請求 → 回應」的處理器，**沒有 WebSocket 升級的機制，也無法在處理器中取得底層 socket**。因此 HTTP 解析與 WebSocket 都由 leanweb 自行實作，傳輸層則使用 `Std.Async.TCP`。

v1.2 另外評估了 `Std.Http.Protocol.H1` 的解析器（Parsec + `Reader` 狀態機）。結論是**暫時保留自製解析器**：`Std.Http` 仍是未穩定的 API，`Reader` 需要額外一層 IO 狀態機才能接上現有的逾時/總時限串流，且方法列舉與標頭字元規則與 leanweb 的寬容度不同。完整比較與後續條件見 `doc/adr/0001-http-parser.md`。

## 目前的限制

- client 沒有連線池與 keep-alive，每個請求都是新連線。回應會完整讀入記憶體（受 `maxBytes` 限制）。
- client 不解壓縮 `gzip`、不處理 cookie、不遵守 `robots.txt`。爬蟲請自行遵守目標網站的規範，並設定適當的 `delayMs`。
- HTML 只擷取 `href`，不執行 JavaScript，也不處理 `<base>` 標籤。
- DNS 使用系統解析器，`timeoutMs` 不包含 DNS 解析時間。
- 不支援 HTTP/2。
- 不做 URL 路徑的百分比解碼以外的正規化（靜態檔案另有 `..`／反斜線／NUL 防護）。
- WebSocket 的訊息總大小與單一訊框大小有上限（單框 16 MiB），超過會關閉連線。
- 伺服器預設只監聽 `127.0.0.1`，對外服務時請透過反向代理，或自行修改監聽位址。
- 有「每次讀取」的閒置逾時與「整個請求」的總時限；但大量連線時的記憶體用量沒有另外限制。
- 每條連線使用一個 OS 執行緒，連線數很高時（數千條以上）會受到系統執行緒數限制。
- 限流以 IP 為單位（可信代理時用 XFF）；IPv6 的精細控制尚未支援。
- 安全標頭的 HSTS 目前不看請求協定（瀏覽器會忽略 HTTP 上的 HSTS）。
- 重啟時舊程序在排空完成前仍佔用監聽埠，無法零停機（自有 socket 尚未實作）。
- WebSocket 升級請求沒有結構化日誌與 HTTP 指標；`/metrics` 是每個程序各自一份。
- session 是無狀態的簽章 cookie：資料都在 cookie 裡（有大小限制），伺服器端無法主動撤銷單一 session。
- Swagger UI 頁面從 CDN 載入 swagger-ui；離線環境會顯示空白頁（spec 本身不受影響）。
