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

namespace Request

def header? (r : Request) (name : String) : Option String :=
  (r.headers.find? (fun p => p.1 == name.toLower)).map (·.2)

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

/-- HTTP 回應。 -/
structure Response where
  status : Nat := 200
  headers : Array (String × String) := #[]
  body : ByteArray := ByteArray.empty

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
  | 500 => "Internal Server Error"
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

/-- 序列化為 HTTP/1.1 位元組，自動加上 Content-Length 與 Connection 標頭。 -/
def serialize (r : Response) (keepAlive : Bool) : ByteArray :=
  let head := s!"HTTP/1.1 {r.status} {statusReason r.status}\r\n" ++
    String.join (r.headers.toList.map fun (k, v) => s!"{k}: {v}\r\n") ++
    s!"content-length: {r.body.size}\r\n" ++
    (if keepAlive then "connection: keep-alive\r\n" else "connection: close\r\n") ++
    "\r\n"
  head.toUTF8 ++ r.body

end Response

/-- 解析請求行與標頭（不含結尾的空行）。 -/
def parseRequestHead (head : String) : Except String (String × String × String × Array (String × String)) :=
  match head.splitOn "\r\n" with
  | [] => .error "empty request"
  | line :: hdrLines =>
    match (line.splitOn " ").filter (!·.isEmpty) with
    | [method, target, version] =>
      let headers := hdrLines.foldl (init := #[]) fun acc l =>
        match l.splitOn ":" with
        | [] => acc
        | k :: vs =>
          if k.isEmpty then acc
          else acc.push (trimStr k |>.toLower, trimStr (":".intercalate vs))
      .ok (method, target, version, headers)
    | _ => .error "malformed request line"

/-- 從串流讀取一個 HTTP 請求。連線乾淨關閉時回傳 none；格式錯誤時拋出例外。 -/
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
      let len := (req.header? "content-length").bind String.toNat? |>.getD 0
      if len > maxBody then throw (IO.userError "payload too large")
      if len == 0 then return some req
      match ← s.readExact len with
      | none => throw (IO.userError "unexpected end of stream in body")
      | some body => return some { req with body := body }

end LeanWeb
