import LeanWeb.Web.Net

namespace LeanWeb

/-- HTTP 請求。標頭名稱一律小寫。 -/
structure Request where
  method : String
  path : String
  query : String
  version : String
  headers : Array (String × String)
  body : ByteArray
  /-- 由分派層指派／沿用的 request id（`x-request-id`）。 -/
  requestId : String := ""
  /-- TCP 對端的 IP（由伺服器填入；未知時為空）。 -/
  peerIp : String := ""
  /-- 這條連線是否為 TLS。 -/
  secure : Bool := false

namespace Request

def header? (r : Request) (name : String) : Option String :=
  (r.headers.find? (fun p => p.1 == name.toLower)).map (·.2)

/-- 解析 `Cookie` 標頭（值不做 URL 解碼）。 -/
def cookies (r : Request) : List (String × String) :=
  ((r.header? "cookie").getD "").splitOn ";"
    |>.filterMap fun kv =>
      match kv.splitOn "=" with
      | [] => none
      | k :: vs => if trimStr k == "" then none else some (trimStr k, trimStr ("=".intercalate vs))

/-- 取得單一 cookie 的值。 -/
def cookie? (r : Request) (name : String) : Option String :=
  (r.cookies.find? (·.1 == name)).map (·.2)

/-- 此請求的可信來源是否為設定的可信代理之一。 -/
def peerIsTrusted (r : Request) (trustedProxies : Array String) : Bool :=
  !r.peerIp.isEmpty && trustedProxies.contains r.peerIp

/-- 用戶端的真實 IP：
    對端是可信代理時，從 `X-Forwarded-For` 由右往左找第一個「不在可信清單內」的位址
    （代理會把看到的對端附加在最右邊，所以這樣可以抵擋客戶端偽造的 XFF）；
    對端不是可信代理時，直接用對端 IP，完全忽略 XFF。 -/
def clientIp (r : Request) (trustedProxies : Array String) : String :=
  if !r.peerIsTrusted trustedProxies then r.peerIp
  else
    let entries := ((r.header? "x-forwarded-for").getD "").splitOn ","
      |>.map trimStr |>.filter (!·.isEmpty)
    Id.run do
      let mut es := entries
      let mut client := r.peerIp
      repeat
        match es.getLast? with
        | none => break
        | some last =>
          if trustedProxies.contains last then
            es := es.dropLast
          else
            client := last
            break
      return client

/-- 請求協定：TLS 直連為 `https`；可信代理宣告的 `X-Forwarded-Proto` 次之；其餘為 `http`。 -/
def scheme (r : Request) (trustedProxies : Array String) : String :=
  if r.secure then "https"
  else match r.peerIsTrusted trustedProxies, r.header? "x-forwarded-proto" with
    | true, some p => p.toLower
    | _, _ => "http"

/-- 查詢字串參數（`?a=1&b=2`）。 -/
def queryParam? (r : Request) (name : String) : Option String :=
  let pairs := (r.query.splitOn "&").filterMap fun kv =>
    match kv.splitOn "=" with
    | [k, v] => some (k, v)
    | [k] => some (k, "")
    | _ => none
  (pairs.find? (fun kv => urlDecode kv.1 == name)).map (fun kv => urlDecode kv.2)

/-- 請求主體的文字內容（UTF-8）。 -/
def bodyText (r : Request) : String := (String.fromUTF8? r.body).getD ""

/-- 解析 `application/x-www-form-urlencoded` 表單（HTML `<form method="post">` 預設的編碼）。 -/
def formParams (r : Request) : List (String × String) :=
  let ct := ((r.header? "content-type").getD "").toLower
  let isForm := decide ((ct.splitOn "application/x-www-form-urlencoded").length > 1)
  if !isForm then []
  else
    (r.bodyText.splitOn "&").filterMap fun kv =>
      match kv.splitOn "=" with
      | [k] => if k.isEmpty then none else some (urlDecode k, "")
      | k :: vs => some (urlDecode k, urlDecode ("=".intercalate vs))
      | [] => none

def formParam? (r : Request) (name : String) : Option String :=
  (r.formParams.find? (·.1 == name)).map (·.2)

def keepAlive (r : Request) : Bool :=
  match r.header? "connection" with
  | some v => v.toLower != "close"
  | none => r.version != "HTTP/1.0"

end Request

/-- 串流回應的寫入器。每次 `write` 立即送出一段資料。 -/
structure ResponseWriter where
  write : ByteArray → IO Unit
  /-- 重新整理輸出（目前 socket 送出即生效，保留給之後的緩衝實作）。 -/
  flush : IO Unit := pure ()

/-- HTTP 回應。 -/
structure Response where
  status : Nat := 200
  headers : Array (String × String) := #[]
  body : ByteArray := ByteArray.empty
  /-- 逐段產生的串流回應；設定時忽略 `body`，並以 chunked 傳輸編碼送出。 -/
  stream : Option (ResponseWriter → IO Unit) := none

def statusReason : Nat → String
  | 101 => "Switching Protocols"
  | 200 => "OK"
  | 201 => "Created"
  | 204 => "No Content"
  | 301 => "Moved Permanently"
  | 302 => "Found"
  | 303 => "See Other"
  | 400 => "Bad Request"
  | 401 => "Unauthorized"
  | 403 => "Forbidden"
  | 404 => "Not Found"
  | 409 => "Conflict"
  | 422 => "Unprocessable Entity"
  | 405 => "Method Not Allowed"
  | 413 => "Payload Too Large"
  | 431 => "Request Header Fields Too Large"
  | 500 => "Internal Server Error"
  | 501 => "Not Implemented"
  | 505 => "HTTP Version Not Supported"
  | 503 => "Service Unavailable"
  | _ => "Unknown"

namespace Response

def text (s : String) (status : Nat := 200) : Response :=
  { status := status, headers := #[("content-type", "text/plain; charset=utf-8")], body := s.toUTF8 }

def html (s : String) (status : Nat := 200) : Response :=
  { status := status, headers := #[("content-type", "text/html; charset=utf-8")], body := s.toUTF8 }

def bytes (b : ByteArray) (contentType : String := "application/octet-stream") (status : Nat := 200) : Response :=
  { status := status, headers := #[("content-type", contentType)], body := b }

/-- 查詢回應標頭（名稱不分大小寫）。 -/
def header? (r : Response) (name : String) : Option String :=
  (r.headers.find? (fun p => p.1 == name.toLower)).map (·.2)

/-- 重新導向（預設 303 See Other，用於表單送出後的 PRG 模式）。 -/
def redirect (location : String) (status : Nat := 303) : Response :=
  { status := status, headers := #[("location", location)], body := ByteArray.empty }

def withHeader (r : Response) (name value : String) : Response :=
  { r with headers := r.headers.push (name, value) }

/-- 設定標頭：取代同名（不分大小寫）既有值，而非附加。 -/
def setHeader (r : Response) (name value : String) : Response :=
  let lowered := name.toLower
  { r with headers := r.headers.filter (fun p => p.1.toLower != lowered) ++ #[(lowered, value)] }

/-- 序列化為 HTTP/1.1 位元組，自動加上 Content-Length 與 Connection 標頭。 -/
def serialize (r : Response) (keepAlive : Bool) : ByteArray :=
  let head := s!"HTTP/1.1 {r.status} {statusReason r.status}\r\n" ++
    String.join (r.headers.toList.map fun (k, v) => s!"{k}: {v}\r\n") ++
    s!"content-length: {r.body.size}\r\n" ++
    (if keepAlive then "connection: keep-alive\r\n" else "connection: close\r\n") ++
    "\r\n"
  head.toUTF8 ++ r.body

end Response

/-- 建立串流回應（由 `produce` 逐段寫出；以 chunked 傳輸編碼送出）。 -/
def Response.streaming (produce : ResponseWriter → IO Unit) (status : Nat := 200)
    (headers : Array (String × String) := #[]) : Response :=
  { status := status, headers := headers, stream := some produce }

/-- Server-Sent Events（SSE）回應：每個事件以 `data: ...\n\n` 寫出。 -/
def Response.sse (produce : ResponseWriter → IO Unit) : Response :=
  Response.streaming produce 200
    #[("content-type", "text/event-stream; charset=utf-8"),
      ("cache-control", "no-cache"),
      ("x-accel-buffering", "no")]

/-- 串流回應由伺服器自行決定框架，移除使用者可能誤加的三個標頭。 -/
private def streamSafeHeaders (hs : Array (String × String)) : Array (String × String) :=
  hs.filter fun (k, _) =>
    let n := k.toLower
    n != "content-length" && n != "transfer-encoding" && n != "connection"

/-- 送出回應。固定長度主體走 `serialize`；串流主體以 chunked 編碼逐段送出，
    結束後送出最後的零長度 chunk（連線隨後關閉）。 -/
def sendResponse (c : Conn) (resp : Response) (keepAlive : Bool) : IO Unit := do
  match resp.stream with
  | none => c.send (resp.serialize keepAlive)
  | some produce =>
    let head := s!"HTTP/1.1 {resp.status} {statusReason resp.status}\r\n" ++
      String.join (streamSafeHeaders resp.headers |>.toList.map fun (k, v) => s!"{k}: {v}\r\n") ++
      "transfer-encoding: chunked\r\nconnection: close\r\n\r\n"
    c.send head.toUTF8
    let w : ResponseWriter := {
      write := fun b => do
        if !b.isEmpty then
          c.send ((natToHex b.size ++ "\r\n").toUTF8 ++ b ++ "\r\n".toUTF8)
      flush := pure () }
    produce w
    c.send "0\r\n\r\n".toUTF8

/-- RFC 9110 的 token 字元（用於請求方法與標頭名稱）。 -/
def isTchar (c : Char) : Bool :=
  c.isAlphanum || "!#$%&'*+-.^_`|~".toList.contains c

def isToken (s : String) : Bool := !s.isEmpty && s.toList.all isTchar

/-- 標頭值不得含控制字元（HTAB 除外）。 -/
def hasControlChar (s : String) : Bool :=
  s.toList.any fun c => (c.toNat < 32 && c != '\t') || c.toNat == 127

/-- 單一請求允許的最大標頭數。 -/
def maxHeaderCount : Nat := 100

/-- 嚴格解析請求行與標頭（不含結尾的空行）。
    錯誤訊息以三位數狀態碼開頭（例如 "400 ..."），由伺服器用來回應對應的狀態碼。 -/
def parseRequestHead (head : String) : Except String (String × String × String × Array (String × String)) := do
  -- 不接受裸的 LF（沒有 CR 的 \n）：與其他實作對請求邊界的理解不一致時是走私攻擊的來源
  let arr := head.toList.toArray
  for i in [0:arr.size] do
    if arr[i]! == '\n' && (i == 0 || arr[i - 1]! != '\r') then
      throw "400 bare LF in request head"
  match head.splitOn "\r\n" with
  | [] => throw "400 empty request"
  | line :: hdrLines =>
    let (method, target, version) ←
      match (line.splitOn " ") with
      | [m, t, v] =>
        if !isToken m then throw "400 invalid method"
        if !t.startsWith "/" then throw "400 request target must be origin-form"
        if v == "HTTP/1.1" || v == "HTTP/1.0" then pure (m, t, v)
        else if v.startsWith "HTTP/" then throw "505 HTTP version not supported"
        else throw "400 malformed request line"
      | _ => throw "400 malformed request line"
    if hdrLines.length > maxHeaderCount then throw "431 too many header fields"
    let mut headers : Array (String × String) := #[]
    for l in hdrLines do
      if l.startsWith " " || l.startsWith "\t" then throw "400 obsolete line folding is not allowed"
      match l.splitOn ":" with
      | k :: vs =>
        if vs.isEmpty then throw "400 header line without colon"
        if !isToken k then throw "400 invalid header name"
        let v := trimStr (":".intercalate vs)
        if hasControlChar v then throw "400 control character in header value"
        headers := headers.push (k.toLower, v)
      | [] => throw "400 invalid header line"
    return (method, target, version, headers)

/-- 請求主體的框架方式（RFC 9112 §6）。 -/
inductive BodyFraming where
  | empty
  | fixed (length : Nat)
  | chunked

/-- 請求的框架（framing）與必要標頭檢查。 -/
def checkFraming (req : Request) (maxBody : Nat) : IO BodyFraming := do
  let cls := req.headers.filter (·.1 == "content-length")
  let tes := req.headers.filter (·.1 == "transfer-encoding")
  let hosts := req.headers.filter (·.1 == "host")
  if req.version == "HTTP/1.1" && hosts.size != 1 then
    throw (IO.userError "400 HTTP/1.1 requires exactly one Host header")
  -- CL 與 TE 同時存在是 request smuggling 的典型來源，直接拒絕
  if !tes.isEmpty then
    if !cls.isEmpty then
      throw (IO.userError "400 both Content-Length and Transfer-Encoding are present")
    if tes.size != 1 then
      throw (IO.userError "400 multiple Transfer-Encoding headers")
    let te := trimStr tes[0]!.2 |>.toLower
    if te != "chunked" then
      throw (IO.userError s!"501 unsupported Transfer-Encoding '{te}'")
    -- HTTP/1.0 沒有 chunked（RFC 9112 §6.1）
    if req.version == "HTTP/1.0" then
      throw (IO.userError "400 chunked Transfer-Encoding is not valid in HTTP/1.0")
    return .chunked
  for h in cls do
    if h.2.isEmpty || !h.2.toList.all Char.isDigit then
      throw (IO.userError "400 invalid Content-Length")
  if cls.any (fun h => h.2 != (cls[0]!).2) then
    throw (IO.userError "400 conflicting Content-Length values")
  let len := match cls[0]? with
    | some h => h.2.toNat?.getD 0
    | none => 0
  if len > maxBody then throw (IO.userError "413 payload too large")
  if len == 0 then return .empty else return .fixed len

/-- 解析 chunk-size 行（`hex [; extension]`）。 -/
private def parseChunkSize (line : String) : Except String Nat :=
  let sizePart := trimStr ((line.splitOn ";").headD "")
  match hexNat? sizePart with
  | some n => .ok n
  | none => .error s!"400 invalid chunk size '{trimStr line}'"

/-- 讀取 chunked 主體結尾的 trailer 區段，直到空行。 -/
private partial def readTrailers (s : Stream) (count : Nat := 0) : IO Unit := do
  if count > 100 then throw (IO.userError "431 too many trailer fields")
  let some line ← s.readUntil "\r\n".toUTF8 8192
    | throw (IO.userError "400 unexpected end of stream in chunked trailer")
  if line.isEmpty then return
  readTrailers s (count + 1)

/-- 逐段解碼 chunked 請求主體（RFC 9112 §7.1）。 -/
private partial def readChunkedBody (s : Stream) (maxBody : Nat) : IO ByteArray := do
  let mut body := ByteArray.empty
  let mut total := 0
  repeat
    let some sizeLineBytes ← s.readUntil "\r\n".toUTF8 8192
      | throw (IO.userError "400 malformed chunked body: missing chunk size line")
    let sizeLine := (String.fromUTF8? sizeLineBytes).getD ""
    let size ← match parseChunkSize sizeLine with
      | .ok n => pure n
      | .error e => throw (IO.userError e)
    if size == 0 then
      readTrailers s
      return body
    if total + size > maxBody then
      throw (IO.userError "413 chunked body exceeds the size limit")
    let some data ← s.readExact size
      | throw (IO.userError "400 unexpected end of stream in chunk data")
    let some crlf ← s.readExact 2
      | throw (IO.userError "400 unexpected end of stream after chunk data")
    if crlf != "\r\n".toUTF8 then
      throw (IO.userError "400 missing CRLF after chunk data")
    body := body ++ data
    total := total + size
  return body

/-- 從串流讀取一個 HTTP 請求。連線乾淨關閉時回傳 none；格式錯誤時拋出以狀態碼開頭的例外。 -/
def readRequest (s : Stream) (maxHead : Nat := 65536) (maxBody : Nat := 10 * 1024 * 1024) :
    IO (Option Request) := do
  match ← s.readUntil "\r\n\r\n".toUTF8 maxHead with
  | none => return none
  | some headBytes =>
    let headStr := String.fromUTF8! headBytes
    match parseRequestHead headStr with
    | .error e => throw (IO.userError e)
    | .ok (method, target, version, headers) =>
      let (path, query) :=
        match target.splitOn "?" with
        | [p] => (p, "")
        | p :: rest => (p, "?".intercalate rest)
        | [] => (target, "")
      let req : Request := { method := method, path := path, query := query,
                             version := version, headers := headers, body := ByteArray.empty }
      match ← checkFraming req maxBody with
      | .empty => return some req
      | .fixed len =>
        match ← s.readExact len with
        | none => throw (IO.userError "400 unexpected end of stream in body")
        | some body => return some { req with body := body }
      | .chunked =>
        let body ← readChunkedBody s maxBody
        return some { req with body := body }

end LeanWeb
