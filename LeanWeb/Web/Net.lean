import Std.Async.TCP
import Std.Sync
import LeanWeb.Util

open Std.Async
open Std.Net

namespace LeanWeb

/-- 伺服器設定。 -/
structure ServerConfig where
  /-- 一次讀取的閒置逾時（毫秒）；HTTP keep-alive 與請求讀取都適用。0 表示不限。 -/
  idleTimeoutMs : Nat := 30000
  /-- WebSocket 連線的閒置逾時（毫秒）。0 表示不限。 -/
  wsIdleTimeoutMs : Nat := 300000
  /-- 同時存在的最大連線數；超過時直接回 503 並關閉。 -/
  maxConnections : Nat := 1024
  deriving Inhabited

/-- 一條 TCP 連線（基於 `Std.Async.TCP`）。 -/
structure Conn where
  sock : TCP.Socket.Client

namespace Conn

def recv (c : Conn) (max : Nat := 16384) : IO (Option ByteArray) :=
  (c.sock.recv? max.toUInt64).block

def send (c : Conn) (bs : ByteArray) : IO Unit :=
  (c.sock.sendAll #[bs]).block

def close (c : Conn) : IO Unit := do
  try
    (c.sock.shutdown).block
  catch _ =>
    pure ()

private def timeoutTag : String := "leanweb:idle-timeout"

/-- 帶閒置逾時的讀取。逾時會關閉連線並回傳 none（與對方關閉的結果相同）。
    讀取與計時器各在獨立執行緒上等待，取先完成者。 -/
def recvTimeout (c : Conn) (ms : Nat) (max : Nat := 16384) : IO (Option ByteArray) := do
  if ms == 0 then
    return ← c.recv max
  let reading ← IO.asTask (c.recv max) (prio := .dedicated)
  let timer ← IO.asTask (IO.sleep ms.toUInt32) (prio := .dedicated)
  let timeoutT : Task (Except IO.Error (Option ByteArray)) := timer.map fun r =>
    match r with
    | .ok _ => .error (IO.userError timeoutTag)
    | .error e => .error e
  match ← IO.waitAny [reading, timeoutT] with
  | .ok v => return v
  | .error e =>
    if (e.toString.splitOn timeoutTag).length > 1 then
      c.close
    return none

end Conn

/-- 回應 503 並關閉（超過連線上限時使用）。 -/
private def overloaded : ByteArray :=
  "HTTP/1.1 503 Service Unavailable\r\ncontent-length: 0\r\nconnection: close\r\n\r\n".toUTF8

/-- 監聽 `host:port`。每個連線在獨立執行緒中執行 `handler`，超過上限的連線直接回 503。 -/
def serve (port : UInt16) (handler : Conn → IO Unit) (config : ServerConfig := {})
    (host : IPv4Addr := IPv4Addr.ofParts 127 0 0 1) : IO Unit := do
  let server ← TCP.Socket.Server.mk
  server.bind (.v4 ⟨host, port⟩)
  server.listen 128
  let active ← Std.Mutex.new (0 : Nat)
  IO.println s!"[leanweb] listening on {host}:{port} (max connections {config.maxConnections})"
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
      let c : Conn := ⟨client⟩
      try
        c.send overloaded
      catch _ =>
        pure ()
      c.close
    else
      let _ ← IO.asTask (prio := .dedicated) (do
        try
          handler ⟨client⟩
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
