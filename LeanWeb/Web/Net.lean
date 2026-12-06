import Std.Async
import Std.Async.TCP
import Std.Sync
import LeanWeb.Util
import LeanWeb.Tls.Ffi

open Std.Async
open Std.Net

namespace LeanWeb

/-- 伺服器設定。 -/
structure ServerConfig where
  /-- 一次讀取的閒置逾時（毫秒）；HTTP keep-alive 與請求讀取都適用。0 表示不限。 -/
  idleTimeoutMs : Nat := 30000
  /-- WebSocket 連線的閒置逾時（毫秒）。0 表示不限。 -/
  wsIdleTimeoutMs : Nat := 300000
  /-- 同時存在的最大連線數；超過時直接回 503 並關閉（TLS 模式下直接關閉）。 -/
  maxConnections : Nat := 1024
  /-- PEM 格式的憑證鏈檔案；與 `tlsKeyFile` 同時設定時啟用 HTTPS/WSS。 -/
  tlsCertFile : String := ""
  tlsKeyFile : String := ""
  deriving Inhabited

namespace ServerConfig
def tlsEnabled (c : ServerConfig) : Bool := !c.tlsCertFile.isEmpty && !c.tlsKeyFile.isEmpty
end ServerConfig

/-- 一條連線。`tls` 為 some 時，所有收發都經過 Rust（rustls）加解密。 -/
structure Conn where
  sock : TCP.Socket.Client
  tls : Option UInt64 := none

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

/-- 關閉連線並釋放 TLS session。 -/
def close (c : Conn) : IO Unit := do
  try
    (c.sock.shutdown).block
  catch _ =>
    pure ()
  match c.tls with
  | some h => Tls.free h
  | none => pure ()

/-- 把 TLS session 待送的密文寫入 socket。 -/
def flushTls (c : Conn) (h : UInt64) : IO Unit := do
  let out ← Tls.outgoing h
  if out.size > 0 then c.rawSend out

/-- 送出應用資料（有 TLS 時先加密）。 -/
def send (c : Conn) (bs : ByteArray) : IO Unit :=
  match c.tls with
  | none => c.rawSend bs
  | some h => do
    Tls.write h bs
    c.flushTls h

/-- 帶閒置逾時的讀取（有 TLS 時回傳解密後的明文）。
    逾時、對方關閉或連線錯誤都回傳 none。 -/
partial def recvTimeout (c : Conn) (ms : Nat) (max : Nat := 16384) : IO (Option ByteArray) := do
  match c.tls with
  | none => c.rawRecvTimeout ms max
  | some h =>
    let p ← Tls.plain h
    if p.size > 0 then return some p
    if Tls.statePeerClosed (← Tls.state h) then return none
    match ← c.rawRecvTimeout ms max with
    | none => return none
    | some bytes =>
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
  let tc : Conn := { c with tls := some h }
  try
    tc.handshake h ms
  catch e =>
    tc.close
    throw e
  return tc

/-- 在已接受的 socket 上做伺服器端 TLS 握手。 -/
def startServerTls (c : Conn) (certFile keyFile : String) (ms : Nat) : IO Conn := do
  let h ← Tls.serverNew certFile keyFile
  let tc : Conn := { c with tls := some h }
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

/-- 監聽 `host:port`。每個連線在獨立執行緒中執行 `handler`，超過上限的連線直接處理（503 或關閉）。 -/
def serve (port : UInt16) (handler : Conn → IO Unit) (config : ServerConfig := {})
    (host : IPv4Addr := IPv4Addr.ofParts 127 0 0 1) : IO Unit := do
  let server ← TCP.Socket.Server.mk
  server.bind (.v4 ⟨host, port⟩)
  server.listen 128
  let active ← Std.Mutex.new (0 : Nat)
  let scheme := if config.tlsEnabled then "https/wss" else "http/ws"
  IO.println s!"[leanweb] listening on {host}:{port} ({scheme}, max connections {config.maxConnections})"
  repeat
    let client ← server.accept.block
    let accepted ← active.atomically do
      let n ← get
      if n >= config.maxConnections then
        pure false
      else
        set (n + 1)
        pure true
    if !accepted then
      let c := Conn.plain client
      unless config.tlsEnabled do
        try
          c.rawSend overloaded
        catch _ =>
          pure ()
      c.close
    else
      let _ ← IO.asTask (prio := .dedicated) (do
        try
          let conn ←
            if config.tlsEnabled then
              Conn.startServerTls (Conn.plain client) config.tlsCertFile config.tlsKeyFile config.idleTimeoutMs
            else
              pure (Conn.plain client)
          handler conn
        catch e =>
          IO.eprintln s!"[leanweb] connection error: {e}"
        active.atomically (modify fun n => n - 1))

/-- 帶緩衝的串流讀取器：HTTP 與 WebSocket 共用，確保 pipeline 與升級後的殘留資料不會遺失。 -/
structure Stream where
  conn : Conn
  buf : IO.Ref ByteArray
  idleMs : Nat

namespace Stream

def new (c : Conn) (idleMs : Nat) : IO Stream := do
  let r ← IO.mkRef ByteArray.empty
  return { conn := c, buf := r, idleMs := idleMs }

/-- 從網路讀取一次資料並加入緩衝；連線關閉或閒置逾時時回傳 false。 -/
def fill (s : Stream) : IO Bool := do
  match ← s.conn.recvTimeout s.idleMs with
  | none => return false
  | some bs =>
    s.buf.modify (· ++ bs)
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
