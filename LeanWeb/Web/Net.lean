import Std.Async.TCP
import LeanWeb.Util

open Std.Async
open Std.Net

namespace LeanWeb

/-- 一條 TCP 連線（基於 `Std.Internal.IO.Async.TCP`）。 -/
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

end Conn

/-- 監聽 `host:port`。每個連線在獨立的 Task 中執行 `handler`。 -/
def serve (port : UInt16) (handler : Conn → IO Unit)
    (host : IPv4Addr := IPv4Addr.ofParts 127 0 0 1) : IO Unit := do
  let server ← TCP.Socket.Server.mk
  server.bind (.v4 ⟨host, port⟩)
  server.listen 128
  IO.println s!"[leanweb] listening on {host}:{port}"
  repeat
    let client ← server.accept.block
    let _ ← IO.asTask (do
      try
        handler ⟨client⟩
      catch e =>
        IO.eprintln s!"[leanweb] connection error: {e}")

/-- 帶緩衝的串流讀取器：HTTP 與 WebSocket 共用，確保 pipeline 與升級後的殘留資料不會遺失。 -/
structure Stream where
  conn : Conn
  buf : IO.Ref ByteArray

namespace Stream

def new (c : Conn) : IO Stream := do
  let r ← IO.mkRef ByteArray.empty
  return { conn := c, buf := r }

/-- 從網路讀取一次資料並加入緩衝；連線關閉時回傳 false。 -/
def fill (s : Stream) : IO Bool := do
  match ← s.conn.recv with
  | none => return false
  | some bs =>
    s.buf.modify (· ++ bs)
    return true

/-- 讀取直到遇到 `pat`（不含 `pat`）。超過 `maxLen` 或連線關閉時回傳 none。 -/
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
