# ADR 0001：HTTP/1.1 解析器——保留自行實作，暫不改用 `Std.Http`

- 狀態：已接受（v1.2）
- 日期：2026-12-06
- 決策者：leanweb 維護者
- 相關程式：`LeanWeb/Web/Http.lean`、`LeanWeb/Web/Net.lean`、`tests/test_http_parser.py`

## 背景

leanweb 目前自行實作 HTTP/1.1 的請求行、標頭、framing（`Content-Length` / `Transfer-Encoding`）與
chunked 主體解碼，錯誤以三位數狀態碼字串回報，再由 `App.handleConn` 轉成對應回應。
Lean 4.36.0 的 `Std.Http` 已包含一套 HTTP/1.1 解析器（`Std.Http.Protocol.H1`），
因此需要評估是否改用標準函式庫、降低自行維護的成本。

v1.2 的驗收要求是：寫一份評估報告（規則差異、維護成本、相容性），並做出決定寫進 ADR。

## 評估範圍

實際閱讀 Lean 4.36.0 原始碼（`~/.elan/toolchains/.../src/lean/Std/Http/`）：

- `Protocol/H1/Parser.lean`：以 `Std.Internal.Parsec` 實作的請求行、標頭、chunked 片段解析器。
- `Protocol/H1/Reader.lean`：純狀態機（`feed` / `needsMoreInput` / `BodyState`）。
- `Protocol/H1/Message.lean`：`Content-Length` / `Transfer-Encoding` 的 framing 判定。
- `Protocol/H1/Error.lean`、`Protocol/H1.lean`：錯誤型別與狀態碼對應。
- `Server/Connection.lean`、`Server/Config.lean`：驅動 `Reader` 的 IO 迴圈與預設限制。

## 規則差異

| 項目 | leanweb 自行實作 | `Std.Http.Protocol.H1`（4.36.0） | 影響 |
|---|---|---|---|
| 方法（method） | 接受任何合法 token，路由不認識就回 404/405 | `Method` 是封閉列舉，未知名稱直接解析失敗（400） | 自訂方法（例如 WebDAV 擴充）在 Std 下會被拒；對一般 REST 無影響 |
| 標頭值字元 | 只拒絕控制字元，允許 obs-text（0x80–0xFF） | 嚴格 ASCII（`HTAB / SP / VCHAR`），拒絕 obs-text 與非 ASCII | 以 UTF-8 直接放進標頭值的客戶端在 Std 下會 400；leanweb 較寬容 |
| 請求行前空行 | 不特別處理（視為 malformed） | 依 RFC 9112 §2.2 跳過最多 8 個空行 | Std 對老舊客戶端較寬容 |
| Host | HTTP/1.1 必須恰好一個 Host | 由 framing/伺服器層檢查（`Message.Head.getSize` 等） | 行為接近 |
| Content-Length 重複 | 值相同可接受，不同回 400 | 多個 CL 視為無法判定（framing 失敗） | 都拒絕走私風險，錯誤碼可能不同 |
| CL + TE | 直接回 400 | framing 回 `none`，由伺服器回錯誤 | 一致 |
| Transfer-Encoding | 只接受單一 `chunked`；其他回 501；HTTP/1.0 回 400 | 支援 chunked；多個 TE 標頭視為失敗；HTTP/1.0 不允許 chunked | 一致 |
| Chunk 擴充／trailer | v1.2 支援 chunk 擴充（忽略內容）與 trailer（略過），trailer 禁止欄位未特別檢查 | 完整解析 chunk extension，並拒絕 framing/routing/認證類 trailer 欄位 | Std 對 trailer injection 的防護較完整 |
| 標頭數上限 | 100（`maxHeaderCount`），回 431 | 預設 100，回 431 | 一致 |
| 標頭總長 | 整個 head 64 KiB（`readUntil maxHead`） | `maxHeaderBytes` 預設 64 KiB | 一致 |
| URI 長度 | 受 head 上限限制，未單獨限制 | `maxUriLength` 預設 8192，超過回 414/400 | Std 較嚴格 |
| 主體上限 | 10 MiB（`readRequest` 預設），回 413 | `maxBodySize` 預設 64 MiB、`maxChunkSize` 8 MiB | 預設值不同，可調 |
| 錯誤碼 | 自行以 `"400 ..."` 字串約定 | `H1.Error` 有明確列舉，`H1.errorResponseStatus` 對應狀態碼 | Std 的錯誤模型較乾淨 |
| 增量讀取 | `Stream`（緩衝 + 逾時 + 總時限）直接餵給解析器 | `Reader` 純狀態機，需自行寫 IO 迴圈，依 `Event.needMoreData` 餵資料 | 整合成本主要在這一層 |

## 維護成本

改用 `Std.Http` 的好處：

- 少維護約 250 行解析器與 chunked 解碼。
- 直接取得 Parsec 的邊界檢查、chunk extension、trailer 防護、明確的錯誤列舉。
- 若未來要支援 HTTP/2 或 `Std.Http.Server`，沿用同一套資料型別較順。

改用 `Std.Http` 的成本：

- `Std.Http` 仍是 `Std`（未穩定）API。專案已知 `Std.Async`、`Std.Http` 在 4.27 與 4.36
  之間已有變動；升級 Lean 時必須重新適配。這正是目前把 `Std` 使用集中在 `Net.lean` 的原因，
  解析器若也依賴 `Std.Http`，風險面會擴大。
- 不是換一個函式就好：需要把 `Reader` 狀態機接上現有的 `Stream`（同步、帶逾時與總時限），
  處理 `Event.needMoreData`、`canContinue`、body stream 與 `Direction.receiving` 的流程。
  預期會新增一層 adapter，程式未必比現在短。
- 行為差異需要重寫測試預期：自訂 method、obs-text 標頭、Host/CL 的錯誤碼、URI 上限等。
- 目前的自製解析器已直接回傳 `"400 ..."` 這種可預測的錯誤字串，`App.handleConn` 靠前三碼決定狀態；
  改成 `H1.Error` 後要重新設計錯誤傳遞。

## 決策

**保留自行實作的 HTTP/1.1 解析器。** 在 v1.2 內完成 chunked 請求主體、ETag/Range 與串流輸出，
並以測試固定現有行為。理由：

1. 現有解析器已通過 33 個原始位元組案例（含走私、標頭格式、請求行、chunked），
   且與 `Stream` 的逾時／總時限／TLS 緩衝整合良好。
2. `Std.Http` 的 Reader 是純狀態機，替換不是零成本，會把「Std API 變動」的風險從 `Net.lean`
   擴散到請求解析核心。
3. leanweb 的錯誤碼與寬容度（允許自訂 method、obs-text 標頭）是刻意選擇，替換會是行為破壞性變更。
4. 真正的收益（chunk extension、trailer 防護、URI 上限）可以在現有解析器上小步補齊，
   不需要一次承擔整套 `Reader`。

## 後續

- 在 v1.3 之前，維持自製解析器；新增功能仍以測試先行的方式補上。
- 若之后升級 Lean 且 `Std.Http` 標為穩定，或需要 `Std.Http.Server`／HTTP/2，
  再開一個獨立版本重新評估（屆時把 `Net.lean` 與解析器的 Std 依賴一起盤點）。
- 目前已知可小步補強：URI 長度上限、trailer 禁止欄位檢查、request line 前的空行處理。
