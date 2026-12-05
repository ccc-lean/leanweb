# leanweb

純 Lean 4 撰寫的 Web 框架，分為兩部分：

- **server**（`LeanWeb.App`、`LeanWeb.Web.*`）：HTTP/1.1、WebSocket（RFC 6455），HTTPS/WSS 透過 TLS 代理。
- **client**（`LeanWeb.Client.*`）：HTTP 請求與爬蟲。HTTP 直接以 TCP 連線；HTTPS 由系統的 `curl` 執行。

- 工具鏈：Lean **4.36.0**（`lean-toolchain`）
- 傳輸層：`Std.Async.TCP`（標準函式庫）
- 其餘全部自行實作：SHA-1、Base64、HTTP/1.1 請求解析與回應序列化、WebSocket 框架編碼／解碼與握手、路由、中介層

## 快速開始

```bash
lake build demo
lake exe demo 8080            # 啟動範例伺服器（預設監聽 127.0.0.1）
```

瀏覽 http://127.0.0.1:8080/ 可以看到 WebSocket 回顯範例頁面。

## 伺服器設定（逾時與連線上限）

```lean
def main : IO Unit :=
  app.run 8080 { idleTimeoutMs := 30000,     -- HTTP 讀取閒置逾時（毫秒）
                 wsIdleTimeoutMs := 300000,  -- WebSocket 閒置逾時（毫秒）
                 maxConnections := 1024 }    -- 同時連線上限，超過回 503
```

- 閒置逾時：每次讀取都有上限。連線閒置超過時間、或只送了一半的請求，會被關閉。WebSocket 每收到一次資料就重設計時，持續活動的連線不會被中斷。
- 連線上限：超過時新連線立即收到 `503 Service Unavailable` 並關閉，不會佔用處理資源。
- 每條連線在獨立的 OS 執行緒（`Task.Priority.dedicated`）中執行，避免阻塞的讀取把工作池耗盡。
- 逾時是用 `Async.race` 讓讀取與計時器在同一個非同步 runtime 中競爭，輸掉的讀取會被取消。早期版本用 OS 執行緒加計時器，逾時後阻塞的讀取無法結束，會讓程序無法退出。

示範程式的參數：`lake exe demo [連接埠] [HTTP 閒置 ms] [最大連線數] [WebSocket 閒置 ms]`。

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
├── Crypto/Base64.lean     Base64
├── Web/Net.lean           Std.Async.TCP 封裝、accept 迴圈、逾時讀取、連線上限、帶緩衝的串流讀取器
├── Web/Http.lean          HTTP/1.1 請求解析、Response 與序列化、keep-alive
├── Web/WebSocket.lean     握手、訊框讀寫（遮罩、16/64 位元長度）、分片、控制訊框
└── App.lean               路由、中介層、HTTP 分派、連線處理（HTTP ↔ WebSocket 升級）
examples/Demo.lean         範例應用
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
- HTTPS：本函式庫沒有 TLS，`https://` 會呼叫系統的 `curl`（需要 curl 在 PATH 中）。`insecureTls := true` 對應 `curl -k`，只用於測試自簽憑證，正式使用請保持 false。

### 爬蟲

```lean
let seed := (Url.parse "http://127.0.0.1:8080/page/1").toOption.get!
let pages ← crawl seed (maxPages := 50) {} (sameHost := true) (delayMs := 200)
  (fun p => IO.println s!"{p.status} {p.url}")
```

- `crawl`：廣度優先（BFS），每頁之間等待 `delayMs`。只追蹤 `text/html` 的 200 回應中的 `href` 連結，並去掉 `#fragment`。`sameHost := true` 時只追蹤與種子相同的 scheme、host、port。
- `extractHrefs html`：擷取 `href` 屬性（大小寫不敏感、單引號或雙引號或無引號、`&amp;` 反轉）。
- 命令列工具：`lake exe crawl <起始網址> [最多頁數] [每頁延遲ms] [是否限同主機 1/0]`

## 測試

```bash
sh tests/run_all.sh
```

需要 `pip install websockets`，HTTPS 測試另需 `openssl` 指令。腳本會依序執行：

| 測試 | 內容 | 結果 |
|---|---|---|
| `CryptoTest` | SHA-1 與 Base64 與 Python `hashlib`/`base64` 的結果逐一比對 | 全部一致 |
| `test_http.py` | 路由、參數、404/405、1 MB POST、keep-alive pipelining、格式錯誤回 400、HTTP/1.0、URL 解碼 | 10/10 |
| `test_ws.py` | 握手（由 `websockets` 驗證 Accept 值）、文字/二進位回顯、126 與 127 長度訊框（200 KB）、50 則依序訊息、ping/pong、關閉、20 個並行連線、未知路徑拒絕 | 9/9 |
| `test_https.py` | 經 TLS 代理的 HTTPS GET 與 WSS 回顯 | PASS |
| `ClientTest` | client 單元測試（URL、相對連結、chunked 解碼、回應解析、href 擷取），以及對 `chunked_server.py` 的即時測試（chunked、重新導向、POST、無長度、迴圈上限、逾時、大小上限），以及經 TLS 代理的 HTTPS | 27/27 |
| `test_crawl.py` | 爬蟲端到端：頁數上限、BFS 順序、同源限制、片段去除、無重複 | 8/8 |
| `test_limits.py` | 閒置連線與只送一半的請求會在逾時後關閉、正常 keep-alive 不受影響、連線上限回 503、釋放名額後可再連線、WebSocket 閒置關閉、持續活動的 WebSocket 不中斷 | 7/7 |

## HTTPS 的實際狀況（重要）

**leanweb 本身不實作 TLS。** 以純 Lean 實作 TLS 1.3（X25519、AES-GCM、SHA-256、憑證鏈驗證）是獨立的大型專案，超出本框架目前的範圍，也無法在沒有經過審計的情況下保證安全性。

建議做法是在前面放一個 TLS 終止的反向代理，leanweb 只處理明文 HTTP：

```
# Caddyfile（自動取得 Let's Encrypt 憑證）
example.com {
    reverse_proxy 127.0.0.1:8080
}
```

WebSocket 經反向代理時，Caddy 與 Nginx 都會自動處理 `Upgrade` 標頭（Nginx 需設定 `proxy_set_header Upgrade $http_upgrade` 與 `Connection "upgrade"`）。

`tests/tls_proxy.py` 是一個用 Python `ssl` 寫的測試用代理，只用來驗證整條 HTTPS/WSS 路徑可以運作，**不要用於正式環境**。

## 關於 `Std.Http`

4.36 的標準函式庫有 `Std.Http`，但它的伺服器 API（`Std.Http.Server.serve`）只提供「請求 → 回應」的處理器，**沒有 WebSocket 升級的機制，也無法在處理器中取得底層 socket**。因此 HTTP 解析與 WebSocket 都由 leanweb 自行實作，傳輸層則使用 `Std.Async.TCP`。若之後 `Std.Http` 支援協定升級，可以把 HTTP 解析換成它。

## 目前的限制

- client 的 HTTPS 依賴系統的 `curl`，每個 HTTPS 請求都會啟動一個 curl 程序，速度較慢；純 Lean 的 TLS 仍未實作。
- client 沒有連線池與 keep-alive，每個請求都是新連線。回應會完整讀入記憶體（受 `maxBytes` 限制）。
- client 不解壓縮 `gzip`、不處理 cookie、不遵守 `robots.txt`。爬蟲請自行遵守目標網站的規範，並設定適當的 `delayMs`。
- HTML 只擷取 `href`，不執行 JavaScript，也不處理 `<base>` 標籤。
- DNS 使用系統解析器，`timeoutMs` 不包含 DNS 解析時間。
- server 不支援 chunked 傳輸編碼（請求與回應都以 `Content-Length` 為準）。
- 不支援 TLS（見上文）與 HTTP/2。
- 不做 URL 路徑的百分比解碼以外的正規化，不提供靜態檔案服務。
- WebSocket 的訊息總大小與單一訊框大小有上限（單框 16 MiB），超過會關閉連線。
- 伺服器預設只監聽 `127.0.0.1`，對外服務時請透過反向代理，或自行修改監聽位址。
- 逾時是「每次讀取」的閒置逾時，不是整個請求的總時限；大量連線時的記憶體用量沒有另外限制。
- 每條連線使用一個 OS 執行緒，連線數很高時（數千條以上）會受到系統執行緒數限制。
