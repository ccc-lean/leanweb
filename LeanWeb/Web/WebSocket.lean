import LeanWeb.Web.Http
import LeanWeb.Crypto.SHA1
import LeanWeb.Crypto.Base64
import LeanWeb.Web.Outbox

namespace LeanWeb

/-- RFC 6455 規定的 GUID。 -/
def wsGuid : String := "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"

/-- 是否為 WebSocket 升級請求。 -/
def isWebSocketUpgrade (r : Request) : Bool :=
  let upgrade := (r.header? "upgrade").getD "" |>.toLower
  let conn := (r.header? "connection").getD "" |>.toLower
  upgrade == "websocket" && (conn.splitOn "upgrade").length > 1

/-- 由 Sec-WebSocket-Key 計算 Sec-WebSocket-Accept。 -/
def acceptKey (key : String) : String :=
  Crypto.base64Encode (Crypto.sha1 (key ++ wsGuid).toUTF8)

/-- 一個 WebSocket 訊息（已合併分片）。 -/
inductive WSMessage where
  | text (s : String)
  | binary (b : ByteArray)

structure Frame where
  fin : Bool
  opcode : UInt8
  payload : ByteArray

/-- 單一訊框的上限，防止記憶體耗盡（16 MiB）。 -/
def maxFrameSize : Nat := 16 * 1024 * 1024

def unmask (data key : ByteArray) : ByteArray := Id.run do
  let mut out := ByteArray.empty
  for i in [0:data.size] do
    out := out.push (data[i]! ^^^ key[i % 4]!)
  return out

/-- 讀取一個訊框（客戶端訊框必定有遮罩；這裡也支援未遮罩的訊框）。 -/
def readFrame (s : Stream) : IO (Option Frame) := do
  let some hdr ← s.readExact 2 | return none
  let b0 := hdr[0]!
  let b1 := hdr[1]!
  let fin := (b0 &&& 0x80) != 0
  let opcode := b0 &&& 0x0F
  let masked := (b1 &&& 0x80) != 0
  let len7 := (b1 &&& 0x7F).toNat
  let len ← do
    if len7 == 126 then
      let some e ← s.readExact 2 | throw (IO.userError "eof in frame length")
      pure (e[0]!.toNat * 256 + e[1]!.toNat)
    else if len7 == 127 then
      let some e ← s.readExact 8 | throw (IO.userError "eof in frame length")
      pure (e.toList.foldl (fun acc x => acc * 256 + x.toNat) 0)
    else
      pure len7
  if len > maxFrameSize then throw (IO.userError "frame too large")
  let key ←
    if masked then
      match ← s.readExact 4 with
      | some k => pure k
      | none => throw (IO.userError "eof in mask")
    else pure ByteArray.empty
  let some raw ← s.readExact len | throw (IO.userError "eof in payload")
  let payload := if masked then unmask raw key else raw
  return some { fin := fin, opcode := opcode, payload := payload }

/-- 編碼伺服器發出的訊框（不遮罩）。 -/
def encodeFrame (opcode : UInt8) (payload : ByteArray) : ByteArray :=
  let n := payload.size
  let header : Array UInt8 :=
    if n < 126 then #[0x80 ||| opcode, n.toUInt8]
    else if n < 65536 then #[0x80 ||| opcode, 126, (n >>> 8).toUInt8, n.toUInt8]
    else
      #[0x80 ||| opcode, 127] ++ (Array.range 8).map fun i =>
        (n.toUInt64 >>> (56 - 8 * i.toUInt64)).toUInt8
  ByteArray.mk header ++ payload

/-- WebSocket 連線。 -/
structure WSConn where
  stream : Stream
  /-- 輸出佇列：所有寫入都先進佇列，由 writer 執行緒送出。 -/
  outbox : Outbox

namespace WSConn

/-- 把訊框加入輸出佇列（不阻塞）。佇列已滿時拋出例外，呼叫端應視為慢客戶端。 -/
def sendFrame (ws : WSConn) (opcode : UInt8) (payload : ByteArray) : IO Unit := do
  let ok ← ws.outbox.push (encodeFrame opcode payload)
  unless ok do
    throw (IO.userError "websocket outbox full (slow consumer)")

def sendText (ws : WSConn) (s : String) : IO Unit := ws.sendFrame 1 s.toUTF8
def sendBinary (ws : WSConn) (b : ByteArray) : IO Unit := ws.sendFrame 2 b
def ping (ws : WSConn) (b : ByteArray := ByteArray.empty) : IO Unit := ws.sendFrame 9 b

/-- 送出關閉訊框（1000 = 正常關閉）。 -/
def close (ws : WSConn) (code : Nat := 1000) : IO Unit :=
  ws.sendFrame 8 (ByteArray.mk #[(code >>> 8).toUInt8, code.toUInt8])

end WSConn

/-- 處理控制訊框與分片，直到取得一則完整的訊息；對方關閉時回傳 none。 -/
partial def wsRecvLoop (ws : WSConn) (acc : Option (UInt8 × ByteArray)) : IO (Option WSMessage) := do
  match ← readFrame ws.stream with
  | none => return none
  | some f =>
    match f.opcode with
    | 0x8 =>
      -- 關閉：回應關閉訊框（回應相同的狀態碼）後結束
      ws.sendFrame 8 (f.payload.extract 0 2)
      return none
    | 0x9 =>
      ws.sendFrame 0xA f.payload
      wsRecvLoop ws acc
    | 0xA =>
      wsRecvLoop ws acc
    | 0x0 | 0x1 | 0x2 =>
      let (op, data) :=
        match acc with
        | none => (f.opcode, f.payload)
        | some (o, d) => (o, d ++ f.payload)
      if f.fin then
        if op == 0x1 then
          match String.fromUTF8? data with
          | some s => return some (.text s)
          | none => throw (IO.userError "invalid UTF-8 in text frame")
        else
          return some (.binary data)
      else
        wsRecvLoop ws (some (op, data))
    | _ => throw (IO.userError s!"unknown websocket opcode {f.opcode}")

/-- 接收下一則訊息。 -/
def WSConn.recv (ws : WSConn) : IO (Option WSMessage) := wsRecvLoop ws none

/-- 回應 101 Switching Protocols 並建立 WebSocket 連線。 -/
def WSConn.handshake (s : Stream) (key : String) (outbox : Outbox) : IO WSConn := do
  let resp :=
    "HTTP/1.1 101 Switching Protocols\r\n" ++
    "upgrade: websocket\r\n" ++
    "connection: Upgrade\r\n" ++
    s!"sec-websocket-accept: {acceptKey key}\r\n\r\n"
  s.conn.send resp.toUTF8
  return { stream := s, outbox := outbox }

end LeanWeb
