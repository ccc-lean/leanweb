# leanweb 後續規劃

目前是 v1.2 進行中（已完成：留言分頁、排空期間 503、解析器強化、CORS、總時限、優雅關閉）。以下規劃依「先補完、再上線、再好用、最後效能」的順序排列。每個版本都有明確的驗收標準，完成後才發下一版。

## v1.2（收尾）

| 項目 | 驗收標準 |
|---|---|
| 請求端 chunked 傳輸編碼 | 解析器支援 chunked 請求主體；非法的 chunk size、缺少結尾、超過大小上限分別回 400／413；新增 chunked 的解析器測試與端到端測試 |
| 評估 `Std.Http` 的 H1 解析元件 | 寫一份評估報告（規則差異、維護成本、相容性）；決定保留自行解析器或改用 Std，並寫進 ADR |
| 靜態檔案 ETag、304、Range | 同一檔案第二次請求回 304；`Range: bytes=` 回 206；測試覆蓋大檔案與邊界值 |
| 串流回應（chunked 輸出、SSE） | `Response` 可以是逐段產生的串流；SSE 端點能持續推送事件；測試用 curl 與 Python 驗證 |

v1.2 結束的條件：全部 156+ 測試在 Linux 與 macOS 都通過，CHANGELOG 定稿，打 tag。

## v1.3：可上線的基本設施

| 項目 | 說明 |
|---|---|
| 持久化的 `MessageStore` 實作 | 先用追加式 JSON 日誌（重啟後還原），再評估 SQLite（`leansqlite` 或 Rust `rusqlite`）。介面已抽象好，路由不用改 |
| 結構化日誌 | 每行一筆 JSON（時間、方法、路徑、狀態、耗時、request id），可由 stdout 收集 |
| request id | 每個請求產生或沿用 `x-request-id`，寫入日誌與回應標頭 |
| `/metrics`（Prometheus 格式） | 請求數、狀態碼分佈、延遲直方圖、目前連線數、WebSocket 客戶端數 |
| 設定檔與環境變數 | 所有 `ServerConfig` 欄位都能由環境變數設定，啟動時印出生效設定 |
| 部署文件 | systemd 單元範例、反向代理範例（Caddy、Nginx）、重啟流程（等舊程序退出） |

## v1.4：框架的開發體驗

| 項目 | 說明 |
|---|---|
| 路由群組與前綴 | `app.group "/api/v1" fun g => ...`，群組可掛共用中介層 |
| 型別化的 path／query 參數 | 用 `FromJson` 或 `FromString` 的 extractor，型別錯誤自動回 422 |
| 統一的錯誤格式 | 所有錯誤回 `{"error": {"code", "message", "request_id"}}` |
| 應用狀態注入 | 取代閉包傳遞，改為 typed state，處理器可以取得 |
| OpenAPI 文件 | 從路由與 `deriving` 的型別產生 OpenAPI JSON，並附 Swagger UI 靜態頁。這是 Lean 相對 FastAPI 的特色 |
| Cookie、session、CSRF | 簽章 cookie（HMAC-SHA256，實作後用 Python `hmac` 比對）、表單的 CSRF token |

## v1.5：安全與網路

| 項目 | 說明 |
|---|---|
| 限流 | 每 IP 的 token bucket，超過回 429 |
| 可信代理 | 只有設定為可信的代理才採用 `X-Forwarded-For` 與 `X-Forwarded-Proto` |
| TLS 進階 | SNI 多憑證、SIGHUP 熱載入憑證、可選的客戶端憑證 |
| 自有監聽 socket（C 實作） | 解決排空期間佔用埠的問題，讓重啟可以不等舊程序 |
| 安全標頭預設值 | HSTS、X-Content-Type-Options、基本 CSP（可關閉） |

HTTP/2 暫不排入。只有在明確需要（例如 gRPC 或瀏覽器多路復用的效能問題）時，才評估 Rust `h2` 的整合成本。

## v1.6：效能與誠實的對照

| 項目 | 說明 |
|---|---|
| 基準測試框架 | 固定的請求情境（靜態檔、JSON、WebSocket 廣播），記錄 CPU、記憶體、延遲分位數 |
| 與 axum、FastAPI 在同一台機器對照 | 相同情境、相同硬體，公開原始數據與腳本，不美化結果 |
| 熱點優化 | 例如 WebSocket 廣播只序列化一次、減少 ByteArray 複製 |
| 連線模型評估 | 評估目前「每連線一個 OS 執行緒」改為 `Std.Async` 非阻塞的成本與收益，有數據才決定 |

## 橫向工作（每個版本都要做）

- **Mac 與 Linux 的 CI**：用你的 GitHub repo 加上 GitHub Actions（macOS 與 Ubuntu 兩個 job，都跑 `run_all.sh`）。這能避免再出現「只在 Linux 通過」的問題，也解決 `ss` 與 `lsof` 這類平台差異。
- **版本與 Lean 工具鏈**：`lean-toolchain` 固定為 4.36.0；升級 Lean 版本要獨立一個版本，並記錄 `Std` API 的變動。
- **CHANGELOG 與 tag**：每個版本的 CHANGELOG 定稿後才打 tag，破壞性變更要明確標示。
- **測試的隔離**：每個測試使用獨立埠，啟動前確認埠可用（已實作）。

## 風險

1. **Std API 持續變動**：`Std.Async`、`Std.Http` 在 4.27 與 4.36 之間已經不同。緩解：鎖定版本，並把 Std 的使用集中在 `Net.lean` 一個檔案。
2. **單核環境的測試時間**：目前完整測試約 5 分鐘，接近單次工具呼叫的上限。緩解：把測試拆成多個 CI job。
3. **Rust 依賴的建置成本**：rustls 與 ring 增加了建置門檻（需要 Rust 與 cc）。緩解：提供預先建置的 release 檔案，或文件化安裝步驟。
4. **排空期間佔埠**：要等 v1.5 的自有 socket 才能根本解決，之前的部署必須依賴「等舊程序退出」。

## 需要你決定的事

1. **目標定位**：要做成可以上線的產品，還是主要用於學習與內部工具？這會影響 v1.3 與 v1.6 的優先順序。
2. **持久化方案**：先用 JSON 日誌，還是直接上 SQLite？
3. **Mac 的驗證**：要不要現在就建立 GitHub Actions，讓每次改動都在 macOS 與 Linux 驗證？我建議先做這件事，因為它會讓之後每個版本都更可靠。
4. **HTTP/2 是否需要**：如果你的應用會用到 gRPC 或大量瀏覽器多路復用，要提前放進 v1.5；否則暫不做。

如果同意這個規劃，我會先把 v1.2 的 chunked 請求主體做完，並同時建立 GitHub Actions 的設定檔讓你在 Mac 上驗證。