# leanweb 路線圖

更新時點：v1.5 部分完成。每個版本完成後更新本文件，記錄已完成與未完成項目。

## 版本狀態

| 版本 | 狀態 | 驗證 |
|---|---|---|
| v1.0 | 完成 | 本機測試 |
| v1.1 | 完成 | 本機測試 |
| v1.2 | 完成 | 188 checks；本機 macOS 全綠，已 commit |
| v1.3 | 完成 | 206 checks |
| v1.4 | 完成 | 238 checks |
| v1.5 | 部分完成 | 254 checks；限流／可信代理／安全標頭完成，TLS 進階與自有 socket 未完成 |
| v1.6 | 未開始 | — |

## 已完成

### v1.0

- HTTP/1.1 伺服器、路由、中介層、WebSocket、TLS（Rust rustls）。

### v1.1

- [x] WebSocket 每連線輸出佇列（`Outbox`），慢客戶端會被斷開
- [x] HTTP 解析安全強化（走私、標頭格式、上限、版本）
- [x] `deriving ToJson, FromJson`、`Response.jsonOf`、`Request.bodyAs`
- [x] CORS 與預檢
- [x] 請求總時限 `requestTimeoutMs`
- [x] 優雅關閉（SIGTERM 排空、排空期間新連線 503）
- [x] TLS session 的執行緒安全與 accept 競爭修正

### v1.2

- [x] 請求端 chunked 主體（extension、trailer、400/413/501 規則）
- [x] 靜態檔案 ETag/304、單一 Range/206/416
- [x] 串流回應（chunked 輸出）與 SSE
- [x] 游標分頁 `limit` / `before`
- [x] `Std.Http` H1 解析器評估與 ADR（保留自製解析器）
- [x] Ubuntu + macOS GitHub Actions
- [x] 測試基礎設施：macOS/Linux 埠清理、RST 容錯

### v1.3

- [x] 持久化 `MessageStore`：追加式 JSON 行、啟動還原、id 續號、損壞行容錯
- [x] 結構化日誌：每請求一行 JSON（time、request_id、method、path、status、duration_ms）
- [x] request id：沿用或產生 `x-request-id`，寫入日誌與回應
- [x] `/metrics`：請求數、狀態碼分佈、延遲直方圖、連線數、WebSocket 客戶端數
- [x] 所有 `ServerConfig` 欄位可由 `LEANWEB_*` 環境變數設定，啟動時印出生效設定
- [x] 部署文件：systemd、Caddy、Nginx、日誌、指標、備份、重啟流程
- [x] `test_observability.py`（18 項）

### v1.4

- [x] 路由群組與前綴（可巢狀；群組中介層只套用到群組內路由）
- [x] 型別化 path／query 參數（`FromParam`，缺少或型別錯誤自動 422）
- [x] 統一錯誤格式 `{"error": {"code", "message", "request_id"}}`（含 `throwHttpError`）
- [x] OpenAPI 3.0 產生器與 Swagger UI 頁面（路徑參數自動轉換）
- [x] Cookie session（簽章 cookie，HMAC-SHA256，SHA-256 以 RFC 向量驗證）
- [x] CSRF 中介層（`x-csrf-token` 或 `_csrf` 表單欄位）
- [x] request id 貫穿全域（標頭、日誌、錯誤內容一致）
- [x] `test_v14.py`（19 項）、`test_session.py`（13 項）、`CryptoTest` 的 SHA-256/HMAC 向量
- [x] 部署文件補上 `LEANWEB_SESSION_SECRET` 的產生與輪替說明

### v1.5（部分）

- [x] 每 IP token bucket 限流（超過 429 ＋ `Retry-After`；`LEANWEB_RATE_LIMIT`）
- [x] 可信代理：只信設定的代理的 `X-Forwarded-For` / `X-Forwarded-Proto`
- [x] 安全標頭中介層：nosniff（預設開）、HSTS、CSP、X-Frame-Options
- [x] 連線層取得對端 IP（`Conn.peerAddr`、`Request.peerIp`/`secure`）
- [x] `test_security.py`（16 項）

### 橫向工作

- [x] Mac 與 Linux 的 CI（GitHub Actions）
- [x] CD：打 `v*` tag 時自動建置各平台執行檔、煙霧測試並發布 GitHub Release（`release.yml`）
- [x] `lean-toolchain` 固定在 4.36.0
- [x] CHANGELOG 隨版本更新
- [x] 測試使用獨立埠並在啟動前確認可用

## 未完成

### v1.5 剩餘

- [ ] TLS 進階：SNI 多憑證、SIGHUP 熱載入、可選客戶端憑證（需 Rust/C FFI 變更）
- [ ] 自有監聽 socket（C 實作），讓重啟可零停機
- [ ] HSTS 依請求協定條件輸出；IPv6 的限流鍵與精細控制

### v1.6：效能與誠實的對照

- [ ] 基準測試框架（靜態檔、JSON、WebSocket 廣播；CPU、記憶體、延遲分位數）
- [ ] 與 axum、FastAPI 在同機同情境對照，公開腳本與原始數據
- [ ] 熱點優化（例如廣播只序列化一次、減少 ByteArray 複製）
- [ ] 評估「每連線一個 OS 執行緒」改成 `Std.Async` 非阻塞的成本與收益

### 其他未完成

- [ ] SQLite 版的 `MessageStore`（目前先用 JSON 行；介面已抽象）
- [ ] 持久化檔案的輪替與線上備份工具
- [ ] 寫入的 `fsync`／耐久性選項（目前依賴關檔，斷電可能遺失最後幾筆）
- [ ] WebSocket 升級請求的結構化日誌與指標
- [ ] 多程序／worker 模式（目前指標是每個程序一份）
- [ ] session 的伺服器端撤銷／雙金鑰輪替（目前為無狀態簽章 cookie）
- [ ] 應用狀態注入（typed state 取代閉包傳遞）
- [ ] HTTP/2（暫不排入；等有 gRPC 或瀏覽器多路復用需求再評估 Rust `h2`）
- [ ] 憑證熱更新（目前需重啟）

## 風險

1. **Std API 持續變動**：`Std.Async`、`Std.Http` 在 4.27 與 4.36 之間已經不同。緩解：鎖定版本，
   並把 Std 的使用集中在 `Net.lean`。
2. **單核環境的測試時間**：完整測試約 5 分鐘，接近單次工具呼叫上限。緩解：把測試拆成多個 CI job。
3. **Rust 依賴的建置成本**：rustls 與 ring 增加建置門檻。緩解：提供預先建置的 release 檔案或文件化安裝。
4. **排空期間佔埠**：自有 socket 尚未實作；目前部署需接受重啟時的短暫中斷。
5. **測試偶發崩潰**：v1.3 驗證時 `clienttest` 曾在 macOS 出現一次 SIGSEGV（重跑三次與整套重跑皆正常），
   尚未定位；若再發生需單獨追查 TLS teardown。

## 需要你決定的事

1. **目標定位**：可上線的產品，或學習／內部工具？會影響 v1.4 與 v1.6 的優先順序（尚未決定）。
2. **持久化**：目前採用 JSON 行（已實作）；是否投入 SQLite？（尚未決定）
3. **HTTP/2**：目前暫不做；若有 gRPC 或大量瀏覽器多路復用需求再提前。
