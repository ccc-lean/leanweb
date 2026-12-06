import Std.Async
import Std.Async.DNS
import LeanWeb.Client.Url
import LeanWeb.Client.Message
import LeanWeb.Web.Net

open Std.Async
open Std.Net

namespace LeanWeb.Client

/-- client 設定。 -/
structure Options where
  /-- 連線與每次讀取的逾時（毫秒）。 -/
  timeoutMs : Nat := 10000
  /-- 最多跟隨幾次重新導向（3xx）。 -/
  maxRedirects : Nat := 5
  /-- 回應大小上限（位元組）。 -/
  maxBytes : Nat := 10 * 1024 * 1024
  userAgent : String := "leanweb-client/0.1"
  /-- HTTPS 信任的 CA 憑證（PEM 檔）。空字串表示使用內建的 Mozilla 根憑證。 -/
  caFile : String := ""
  /-- 額外的請求標頭。 -/
  headers : Array (String × String) := #[]
  deriving Inhabited

/-- 請求結果：`url` 是跟隨重新導向後的最終網址。 -/
structure Reply where
  url : Url
  response : Response

namespace Reply

def text (r : Reply) : String := (String.fromUTF8? r.response.body).getD ""
def status (r : Reply) : Nat := r.response.status

end Reply

/-- 解析主機名稱為 IPv4 位址（支援 IP 字面值，會交給系統 DNS 解析）。 -/
def resolveIPv4 (host : String) : IO IPv4Addr := do
  let ips ← (Std.Async.DNS.getAddrInfo host "").block
  for ip in ips do
    match ip with
    | Std.Net.IPAddr.v4 a => return a
    | _ => pure ()
  throw (IO.userError s!"no IPv4 address for {host}")

/-- 建立到 host:port 的 TCP 連線。 -/
def connectTo (host : String) (port : UInt16) (timeoutMs : Nat) : IO Conn := do
  let addr ← resolveIPv4 host
  let sock ← TCP.Socket.Client.mk
  let sa : Std.Net.SocketAddress := Std.Net.SocketAddress.v4 ⟨addr, port⟩
  let connected : Std.Async.Async Bool := do
    sock.connect sa
    pure true
  let timer : Std.Async.Async Bool := do
    Std.Async.sleep (Std.Time.Millisecond.Offset.ofInt (Int.ofNat timeoutMs))
    pure false
  if (← (Std.Async.Async.race connected timer).block) then
    return Conn.plain sock
  else
    throw (IO.userError s!"connect timeout: {host}:{port}")

/-- 讀取直到對方關閉（每次讀取有閒置逾時，總大小有上限）。有 TLS 時回傳解密後的內容。 -/
partial def readAll (c : Conn) (acc : ByteArray) (opts : Options) : IO ByteArray := do
  match ← c.recvTimeout opts.timeoutMs with
  | none => return acc
  | some chunk =>
    let acc' := acc ++ chunk
    if acc'.size > opts.maxBytes then
      throw (IO.userError s!"response larger than {opts.maxBytes} bytes")
    readAll c acc' opts

def mergeHeaders (opts : Options) : Array (String × String) :=
  #[("user-agent", opts.userAgent)] ++ opts.headers

/-- 送出一次 HTTP/1.1 請求（不跟隨重新導向）。https 會先做 TLS 握手。 -/
def requestOnce (opts : Options) (method : String) (url : Url) (body : ByteArray) : IO Response := do
  let tcp ← connectTo url.host url.port opts.timeoutMs
  let conn ←
    if url.scheme == "https" then tcp.startClientTls url.host opts.caFile opts.timeoutMs
    else pure tcp
  let hostHeader :=
    if url.port == Url.defaultPort url.scheme then url.host else s!"{url.host}:{url.port}"
  let raw ← try
      conn.send (serializeRequest method hostHeader url.path (mergeHeaders opts) body)
      readAll conn ByteArray.empty opts
    finally
      conn.close
  match parseResponse raw with
  | .ok r => return r
  | .error e => throw (IO.userError s!"bad response from {url.host}: {e}")

def isRedirect (s : Nat) : Bool := s == 301 || s == 302 || s == 303 || s == 307 || s == 308

/-- 送出請求並跟隨重新導向。 -/
partial def fetch (opts : Options) (method : String) (url : Url) (body : ByteArray) (hops : Nat) : IO Reply := do
  let resp ← requestOnce opts method url body
  match resp.header? "location" with
  | some loc =>
    if isRedirect resp.status && hops < opts.maxRedirects then
      match Url.resolve url loc with
      | some next =>
        -- 303 一律改為 GET；301/302 對 POST 也改為 GET（與主流瀏覽器一致）
        let switchToGet := resp.status == 303 || ((resp.status == 301 || resp.status == 302) && method == "POST")
        let (m, b) := if switchToGet then ("GET", ByteArray.empty) else (method, body)
        fetch opts m next b (hops + 1)
      | none => return { url := url, response := resp }
    else return { url := url, response := resp }
  | none => return { url := url, response := resp }

/-- 發出任意方法的 HTTP 請求，例如 `request "POST" "http://x/api" opts body`。 -/
def request (method : String) (rawUrl : String) (opts : Options := {})
    (body : ByteArray := ByteArray.empty) : IO Reply := do
  match Url.parse rawUrl with
  | .error e => throw (IO.userError e)
  | .ok url => fetch opts method.toUpper url body 0

def get (rawUrl : String) (opts : Options := {}) : IO Reply :=
  request "GET" rawUrl opts

def post (rawUrl : String) (body : ByteArray) (opts : Options := {}) : IO Reply :=
  request "POST" rawUrl opts body

def getText (rawUrl : String) (opts : Options := {}) : IO String := do
  return (← get rawUrl opts).text

end LeanWeb.Client
