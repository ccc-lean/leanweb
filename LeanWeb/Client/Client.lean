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
  /-- 僅供測試：HTTPS 時不驗證憑證（對應 curl -k）。正式使用請保持 false。 -/
  insecureTls : Bool := false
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
    return ⟨sock⟩
  else
    throw (IO.userError s!"connect timeout: {host}:{port}")

/-- 讀取直到對方關閉（每次讀取有閒置逾時，總大小有上限）。 -/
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

/-- 直接以 TCP 送出 HTTP/1.1 請求（http）。 -/
def requestTCP (opts : Options) (method : String) (url : Url) (body : ByteArray) : IO Response := do
  let conn ← connectTo url.host url.port opts.timeoutMs
  let hostHeader :=
    if url.port == Url.defaultPort url.scheme then url.host else s!"{url.host}:{url.port}"
  conn.send (serializeRequest method hostHeader url.path (mergeHeaders opts) body)
  let raw ← readAll conn ByteArray.empty opts
  conn.close
  match parseResponse raw with
  | .ok r => return r
  | .error e => throw (IO.userError s!"bad response from {url.host}: {e}")

/-- 透過系統的 `curl` 發出 HTTPS 請求（本函式庫沒有 TLS 實作）。 -/
def requestCurl (opts : Options) (method : String) (url : Url) (body : ByteArray) : IO Response := do
  let stamp ← IO.monoNanosNow
  let base := s!"/tmp/leanweb-curl-{stamp}"
  let hdrFile := base ++ ".h"
  let bodyFile := base ++ ".b"
  let inFile := base ++ ".in"
  let hasBody := body.size > 0
  if hasBody then IO.FS.writeBinFile inFile body
  let headerArgs := (mergeHeaders opts).toList.foldr (fun (k, v) acc => "-H" :: s!"{k}: {v}" :: acc) []
  let args : Array String :=
    #["-sS", "--http1.1", "--max-time", toString (opts.timeoutMs / 1000 + 1),
      "--max-filesize", toString opts.maxBytes,
      "-X", method, "-D", hdrFile, "-o", bodyFile] ++
    (if opts.insecureTls then #["-k"] else #[]) ++ headerArgs.toArray ++
    (if hasBody then #["--data-binary", "@" ++ inFile] else #[]) ++
    #[url.toString]
  let out ← IO.Process.output { cmd := "curl", args := args }
  let cleanup : IO Unit := do
    for f in [hdrFile, bodyFile, inFile] do
      try IO.FS.removeFile f catch _ => pure ()
  if out.exitCode != 0 then
    cleanup
    throw (IO.userError s!"curl failed ({out.exitCode}): {out.stderr.trimAsciiEnd}")
  let hdrRaw ← IO.FS.readBinFile hdrFile
  let bodyBytes ← IO.FS.readBinFile bodyFile
  cleanup
  -- -D 可能含多段標頭（例如 100 Continue）；取最後一段
  let blocks := (String.fromUTF8! hdrRaw).splitOn "\r\n\r\n" |>.filter (!·.isEmpty)
  match blocks.getLast? with
  | none => throw (IO.userError "curl produced no headers")
  | some last =>
    match parseHead last with
    | .ok (status, headers) => return { status := status, headers := headers, body := bodyBytes }
    | .error e => throw (IO.userError e)

def isRedirect (s : Nat) : Bool := s == 301 || s == 302 || s == 303 || s == 307 || s == 308

/-- 送出請求並跟隨重新導向。 -/
partial def fetch (opts : Options) (method : String) (url : Url) (body : ByteArray) (hops : Nat) : IO Reply := do
  let resp ←
    if url.scheme == "https" then requestCurl opts method url body
    else requestTCP opts method url body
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
