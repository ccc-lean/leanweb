# leanweb

純 Lean 4 撰寫的 Web 框架：HTTP/1.1、WebSocket（RFC 6455），以及透過 TLS 代理支援 HTTPS/WSS。

- 工具鏈：Lean **4.36.0**（`lean-toolchain`）
- 傳輸層：`Std.Async.TCP`（標準函式庫）
- 其餘全部自行實作：SHA-1、Base64、HTTP/1.1 請求解析與回應序列化、WebSocket 框架編碼／解碼與握手、路由、中介層

## 快速開始

```bash
lake build demo
lake exe demo 8080            # 啟動範例伺服器（預設監聽 127.0.0.1）
```

瀏覽 http://127.0.0.1:8080/ 可以看到 WebSocket 回顯範例頁面。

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
├── Web/Net.lean           Std.Async.TCP 封裝、accept 迴圈、帶緩衝的串流讀取器
├── Web/Http.lean          HTTP/1.1 請求解析、Response 與序列化、keep-alive
├── Web/WebSocket.lean     握手、訊框讀寫（遮罩、16/64 位元長度）、分片、控制訊框
└── App.lean               路由、中介層、HTTP 分派、連線處理（HTTP ↔ WebSocket 升級）
examples/Demo.lean         範例應用
tests/                     測試（見下方）
```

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

- 不支援 chunked 傳輸編碼（請求與回應都以 `Content-Length` 為準）。
- 不支援 TLS（見上文）與 HTTP/2。
- 路徑不做正規化（例如 `..` 與重複的斜線），不提供靜態檔案服務。
- WebSocket 單一訊框的大小上限為 16 MiB，超過會關閉連線；分片訊息的總大小目前沒有上限。
- 伺服器預設只監聽 `127.0.0.1`，對外服務時請透過反向代理，或自行修改監聽位址。
