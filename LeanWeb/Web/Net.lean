import Std.Async
import Std.Async.TCP
import Std.Sync
import LeanWeb.Util
import LeanWeb.Tls.Ffi
import LeanWeb.Web.Signal

open Std.Async
open Std.Net

namespace LeanWeb

/-- 伺服器設定。 -/
structure ServerConfig where
  /-- 一次讀取的閒置逾時（毫秒）；HTTP keep-alive 與請求讀取都適用。0 表示不限。 -/
  idleTimeoutMs : Nat := 30000
  /-- WebSocket 連線的閒置逾時（毫秒）。0 表示不限。 -/
  wsIdleTimeoutMs : Nat := 300000
  /-- 收到停止信號後，等待既有連線結束的最長時間（毫秒）；超過即放棄並退出。 -/
  shutdownTimeoutMs : Nat := 10000
  /-- 讀取「一個請求」（標頭加主體）的總時限（毫秒）；超過即關閉連線。0 表示不限。 -/
  requestTimeoutMs : Nat := 30000
  /-- 每條 WebSocket 連線的輸出佇列上限（訊框數）；超過即斷開該慢客戶端。 -/
  wsOutboxLimit : Nat := 256
  /-- 同時存在的最大連線數；超過時直接回 503 並關閉（TLS 模式下直接關閉）。 -/
  maxConnections : Nat := 1024
  /-- PEM 格式的憑證鏈檔案；與 `tlsKeyFile` 同時設定時啟用 HTTPS/WSS。 -/
  tlsCertFile : String := ""
  tlsKeyFile : String := ""
  /-- 目前連線數變化時的回呼（用於 `/metrics` 等可觀測性功能）。 -/
  onActiveConnections : Option (Nat → IO Unit) := none
  deriving Inhabited

namespace ServerConfig

def tlsEnabled (c : ServerConfig) : Bool := !c.tlsCertFile.isEmpty && !c.tlsKeyFile.isEmpty

/-- 所有欄位都能由 `LEANWEB_*` 環境變數覆寫；未設定的欄位沿用 `base`。 -/
def fromEnv (base : ServerConfig := {}) : IO ServerConfig := do
  let nat (name : String) (d : Nat) : IO Nat :=
    return ((← IO.getEnv name).bind String.toNat?).getD d
  let str (name : String) (d : String) : IO String :=
    return (← IO.getEnv name).getD d
  let idleTimeoutMs ← nat "LEANWEB_IDLE_TIMEOUT_MS" base.idleTimeoutMs
  let wsIdleTimeoutMs ← nat "LEANWEB_WS_IDLE_TIMEOUT_MS" base.wsIdleTimeoutMs
  let shutdownTimeoutMs ← nat "LEANWEB_SHUTDOWN_TIMEOUT_MS" base.shutdownTimeoutMs
  let requestTimeoutMs ← nat "LEANWEB_REQUEST_TIMEOUT_MS" base.requestTimeoutMs
  let wsOutboxLimit ← nat "LEANWEB_WS_OUTBOX_LIMIT" base.wsOutboxLimit
  let maxConnections ← nat "LEANWEB_MAX_CONNECTIONS" base.maxConnections
  let tlsCertFile ← str "LEANWEB_TLS_CERT_FILE" base.tlsCertFile
  let tlsKeyFile ← str "LEANWEB_TLS_KEY_FILE" base.tlsKeyFile
  return { base with
    idleTimeoutMs := idleTimeoutMs
    wsIdleTimeoutMs := wsIdleTimeoutMs
    shutdownTimeoutMs := shutdownTimeoutMs
    requestTimeoutMs := requestTimeoutMs
    wsOutboxLimit := wsOutboxLimit
    maxConnections := maxConnections
    tlsCertFile := tlsCertFile
    tlsKeyFile := tlsKeyFile }

/-- 單行的生效設定摘要（不含回呼）；啟動時印出。 -/
def describe (c : ServerConfig) : String :=
  s!"idleTimeoutMs={c.idleTimeoutMs} wsIdleTimeoutMs={c.wsIdleTimeoutMs} \
     requestTimeoutMs={c.requestTimeoutMs} shutdownTimeoutMs={c.shutdownTimeoutMs} \
     wsOutboxLimit={c.wsOutboxLimit} maxConnections={c.maxConnections} \
     tls={if c.tlsEnabled then c.tlsCertFile ++ "," ++ c.tlsKeyFile else "off"}"

end ServerConfig

/-- 一條連線。`tls` 為 some 時，所有收發都經過 Rust（rustls）加解密。 -/
structure Conn where
  sock : TCP.Socket.Client
  /-- 對端的 IP 字串（accept 時取得；未知時為空）。 -/
  peerAddr : String := ""
  tls : Option UInt64 := none
  /-- TLS session 不是執行緒安全的：有 TLS 時，所有對 session 的操作都在此鎖下進行。 -/
  tlsLock : Option (Std.Mutex Unit) := none

namespace Conn

def plain (sock : TCP.Socket.Client) : Conn := { sock := sock, tls := none }

/-- 原始（未加密）的 socket 寫入。 -/
def rawSend (c : Conn) (bs : ByteArray) : IO Unit :=
  (c.sock.sendAll #[bs]).block

/-- 原始 socket 讀取，帶閒置逾時。讀取與計時器在同一個非同步 runtime 中競爭（Async.race），
    輸掉的讀取會被取消，不會留下阻塞中的執行緒。逾時或對方關閉皆回傳 none。 -/
def rawRecvTimeout (c : Conn) (ms : Nat) (max : Nat := 16384) : IO (Option ByteArray) := do
  if ms == 0 then
    return ← (c.sock.recv? max.toUInt64).block
  let reading : Async (Option ByteArray) := c.sock.recv? max.toUInt64
  let timer : Async (Option ByteArray) := do
    sleep (Std.Time.Millisecond.Offset.ofInt (Int.ofNat ms))
    pure none
  (Async.race reading timer).block

/-- 在 TLS 鎖下執行 `act`（無 TLS 時直接執行）。 -/
def locked (c : Conn) (act : IO α) : IO α :=
  match c.tlsLock with
  | some m => m.atomically act
  | none => act

/-- 關閉連線並釋放 TLS session。 -/
def close (c : Conn) : IO Unit := do
  try
    (c.sock.shutdown).block
  catch _ =>
    pure ()
  match c.tls with
  | some h => c.locked (Tls.free h)
  | none => pure ()

/-- 把 TLS session 待送的密文寫入 socket。 -/
def flushTls (c : Conn) (h : UInt64) : IO Unit := do
  let out ← Tls.outgoing h
  if out.size > 0 then c.rawSend out

/-- 送出應用資料（有 TLS 時先加密）。 -/
def send (c : Conn) (bs : ByteArray) : IO Unit :=
  match c.tls with
  | none => c.rawSend bs
  | some h => c.locked do
    Tls.write h bs
    c.flushTls h

/-- 帶閒置逾時的讀取（有 TLS 時回傳解密後的明文）。
    逾時、對方關閉或連線錯誤都回傳 none。 -/
partial def recvTimeout (c : Conn) (ms : Nat) (max : Nat := 16384) : IO (Option ByteArray) := do
  match c.tls with
  | none => c.rawRecvTimeout ms max
  | some h =>
    let p ← c.locked (Tls.plain h)
    if p.size > 0 then return some p
    if Tls.statePeerClosed (← c.locked (Tls.state h)) then return none
    match ← c.rawRecvTimeout ms max with
    | none => return none
    | some bytes =>
      c.locked do
        Tls.feed h bytes
        c.flushTls h
      c.recvTimeout ms max

/-- 完成 TLS 握手（客戶端或伺服器端皆可）。 -/
partial def handshake (c : Conn) (h : UInt64) (ms : Nat) : IO Unit := do
  c.flushTls h
  if !Tls.stateHandshaking (← Tls.state h) then return
  match ← c.rawRecvTimeout ms with
  | none => throw (IO.userError "tls handshake: connection closed or timed out")
  | some bytes =>
    Tls.feed h bytes
    c.handshake h ms

/-- 在已連線的 socket 上做客戶端 TLS 握手。 -/
def startClientTls (c : Conn) (host caFile : String) (ms : Nat) : IO Conn := do
  let h ← Tls.clientNew host caFile
  let tc : Conn := { c with tls := some h, tlsLock := some (← Std.Mutex.new ()) }
  try
    tc.handshake h ms
  catch e =>
    tc.close
    throw e
  return tc

/-- 在已接受的 socket 上做伺服器端 TLS 握手。 -/
def startServerTls (c : Conn) (certFile keyFile : String) (ms : Nat) : IO Conn := do
  let h ← Tls.serverNew certFile keyFile
  let tc : Conn := { c with tls := some h, tlsLock := some (← Std.Mutex.new ()) }
  try
    tc.handshake h ms
  catch e =>
    tc.close
    throw e
  return tc

end Conn

/-- 回應 503 並關閉（超過連線上限時使用）。 -/
private def overloaded : ByteArray :=
  "HTTP/1.1 503 Service Unavailable\r\ncontent-length: 0\r\nconnection: close\r\n\r\n".toUTF8

/-- 排空期間使用的 503（告知客戶端服務正在關閉）。 -/
private def overloadedClose : ByteArray :=
  "HTTP/1.1 503 Service Unavailable\r\nretry-after: 1\r\ncontent-length: 0\r\nconnection: close\r\n\r\n".toUTF8

/-- 監聽 `host:port`。每個連線在獨立執行緒中執行 `handler`，超過上限的連線直接處理（503 或關閉）。 -/
def serve (port : UInt16) (handler : Conn → IO Unit) (config : ServerConfig := {})
    (host : IPv4Addr := IPv4Addr.ofParts 127 0 0 1) : IO Unit := do
  let server ← TCP.Socket.Server.mk
  server.bind (.v4 ⟨host, port⟩)
  server.listen 128
  let active ← Std.Mutex.new (0 : Nat)
  let scheme := if config.tlsEnabled then "https/wss" else "http/ws"
  let notify (n : Nat) : IO Unit :=
    match config.onActiveConnections with
    | some f => try f n catch _ => pure ()
    | none => pure ()
  IO.println s!"[leanweb] listening on {host}:{port} ({scheme})"
  IO.println s!"[leanweb] config: {config.describe}"
  installStopHandler
  -- accept 在專用執行緒中阻塞等待（不做 race 取消，避免「剛接受的連線被丟掉」）
  let _acceptor ← IO.asTask (prio := .dedicated) do
    repeat
      let client ← try server.accept.block catch e => do
        IO.eprintln s!"[leanweb] accept error: {e}"
        IO.sleep 50
        continue
      if ← stopRequested then
        -- 排空期間：新連線立即得到 503（不讓它卡在 backlog 等逾時），然後繼續處理下一個
        let c := Conn.plain client
        unless config.tlsEnabled do
          try
            c.rawSend overloadedClose
          catch _ =>
            pure ()
        c.close
        continue
      let newCount? ← active.atomically do
        let n ← get
        if n >= config.maxConnections then
          pure none
        else
          set (n + 1)
          pure (some (n + 1))
      match newCount? with
      | none =>
        let c := Conn.plain client
        unless config.tlsEnabled do
          try
            c.rawSend overloaded
          catch _ =>
            pure ()
        c.close
      | some n =>
        notify n
        let peerIp ←
          match (← (client.getPeerName).toBaseIO) with
          | .ok sa => pure (toString sa.ipAddr)
          | .error _ => pure ""
        let _ ← IO.asTask (prio := .dedicated) (do
          try
            let conn ←
              if config.tlsEnabled then
                Conn.startServerTls { (Conn.plain client) with peerAddr := peerIp } config.tlsCertFile config.tlsKeyFile config.idleTimeoutMs
              else
                pure { (Conn.plain client) with peerAddr := peerIp }
            handler conn
          catch e =>
            IO.eprintln s!"[leanweb] connection error: {e}"
          let left ← active.atomically do
            let n ← get
            let n := if n == 0 then 0 else n - 1
            set n
            pure n
          notify left)
  -- 主執行緒：等待停止信號
  repeat
    if ← stopRequested then break
    IO.sleep 100
  -- 優雅關閉：不再接受新連線，等既有連線結束（最多 shutdownTimeoutMs）
  let n ← active.atomically get
  IO.println s!"[leanweb] shutting down: waiting for {n} active connection(s)"
  let deadline := (← IO.monoMsNow) + config.shutdownTimeoutMs
  repeat
    let left ← active.atomically get
    if left == 0 || (← IO.monoMsNow) >= deadline then break
    IO.sleep 50
  let left ← active.atomically get
  IO.println s!"[leanweb] stopped ({left} connection(s) abandoned)"
  notify 0

/-- 帶緩衝的串流讀取器：HTTP 與 WebSocket 共用，確保 pipeline 與升級後的殘留資料不會遺失。 -/
structure Stream where
  conn : Conn
  buf : IO.Ref ByteArray
  idleMs : Nat
  /-- 單一請求的總時限預算（毫秒）；0 表示沒有。 -/
  budgetMs : IO.Ref Nat
  /-- 總時限的絕對期限（單調時鐘毫秒）；0 表示尚未開始計時。 -/
  deadlineMs : IO.Ref Nat

namespace Stream

def new (c : Conn) (idleMs : Nat) : IO Stream := do
  let r ← IO.mkRef ByteArray.empty
  let b ← IO.mkRef 0
  let d ← IO.mkRef 0
  return { conn := c, buf := r, idleMs := idleMs, budgetMs := b, deadlineMs := d }

/-- 設定一個請求的總時限預算（0 表示清除）。計時從「第一個位元組到達」才開始，
    因此 keep-alive 的閒置等待只受閒置逾時限制，不受總時限影響。 -/
def setDeadline (s : Stream) (budget : Nat) : IO Unit := do
  s.budgetMs.set budget
  s.deadlineMs.set 0

/-- 從網路讀取一次資料並加入緩衝；連線關閉、閒置逾時或超過總時限時回傳 false。
    每次等待的時間取「閒置逾時」與「剩餘總時限」的較小值。 -/
def fill (s : Stream) : IO Bool := do
  let budget ← s.budgetMs.get
  let deadline ← s.deadlineMs.get
  let mut wait := s.idleMs
  if deadline > 0 then
    let now ← IO.monoMsNow
    if now >= deadline then return false
    let remaining := deadline - now
    wait := if wait == 0 then remaining else min wait remaining
  match ← s.conn.recvTimeout wait with
  | none => return false
  | some bs =>
    s.buf.modify (· ++ bs)
    -- 第一個位元組到達時開始計時
    if deadline == 0 && budget > 0 then
      s.deadlineMs.set ((← IO.monoMsNow) + budget)
    return true

/-- 讀取直到遇到 `pat`（不含 `pat`）。超過 `maxLen`、連線關閉或逾時時回傳 none。 -/
def readUntil (s : Stream) (pat : ByteArray) (maxLen : Nat) : IO (Option ByteArray) := do
  repeat
    let b ← s.buf.get
    match findSeq b pat with
    | some i =>
      s.buf.set (b.extract (i + pat.size) b.size)
      return some (b.extract 0 i)
    | none =>
      if b.size > maxLen then return none
      if !(← s.fill) then return none
  return none

/-- 恰好讀取 `n` 個位元組。 -/
def readExact (s : Stream) (n : Nat) : IO (Option ByteArray) := do
  repeat
    let b ← s.buf.get
    if b.size >= n then
      s.buf.set (b.extract n b.size)
      return some (b.extract 0 n)
    if !(← s.fill) then return none
  return none

end Stream
end LeanWeb
