import LeanWeb

open LeanWeb LeanWeb.Client

/-- 單元測試用的斷言輔助。 -/
def expectEq [BEq α] [Repr α] (name : String) (got expected : α) : IO Bool := do
  let out ← IO.getStdout
  if got == expected then
    out.putStrLn s!"PASS {name}"
    out.flush
    return true
  else
    out.putStrLn s!"FAIL {name}: got {repr got}, expected {repr expected}"
    out.flush
    return false

def bytesOf (s : String) : ByteArray := s.toUTF8

def unitTests : IO (Array Bool) := do
  let mut r : Array Bool := #[]
  -- URL 解析
  let u := Url.parse "http://Example.com:8080/a/b?x=1#frag"
  r := r.push (← expectEq "url parse host/port/path" (u.toOption.map (fun u => (u.host, u.port.toNat, u.path))) (some ("example.com", 8080, "/a/b?x=1")))
  let u2 := (Url.parse "https://h.org").toOption.get!
  r := r.push (← expectEq "url default https port and path" (u2.port.toNat, u2.path) (443, "/"))
  r := r.push (← expectEq "url rejects other schemes" ((Url.parse "ftp://x/y").toOption.isSome) false)
  -- 相對連結解析
  let base := (Url.parse "http://h.org/a/b/c.html").toOption.get!
  let res (ref : String) : Option String := (Url.resolve base ref).map Url.toString
  r := r.push (← expectEq "resolve ../d.html" (res "../d.html") (some "http://h.org/a/d.html"))
  r := r.push (← expectEq "resolve sibling" (res "e.html") (some "http://h.org/a/b/e.html"))
  r := r.push (← expectEq "resolve root-relative" (res "/x?q=1") (some "http://h.org/x?q=1"))
  r := r.push (← expectEq "resolve protocol-relative" (res "//other.org/y") (some "http://other.org/y"))
  r := r.push (← expectEq "resolve absolute" (res "https://z.org/q") (some "https://z.org/q"))
  r := r.push (← expectEq "resolve drops fragment-only link" (res "#top") none)
  r := r.push (← expectEq "normalize ./ and ../" (Url.normalizePath "/a/./b/../c") "/a/c")
  -- chunked 解碼
  let dec := (decodeChunked (bytesOf "4\r\nWiki\r\n5\r\npedia\r\n0\r\n\r\n")).toOption
  r := r.push (← expectEq "chunked decode" (dec.map (fun b => String.fromUTF8! b)) (some "Wikipedia"))
  r := r.push (← expectEq "chunked with extension" ((decodeChunked (bytesOf "a;foo=bar\r\n0123456789\r\n0\r\n\r\n")).toOption.map (fun b => b.size)) (some 10))
  r := r.push (← expectEq "chunked rejects truncation" ((decodeChunked (bytesOf "10\r\nabc")).toOption.isSome) false)
  -- 回應解析
  let p1 := parseResponse (bytesOf "HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhelloEXTRA")
  r := r.push (← expectEq "response content-length trims body" (p1.toOption.map (fun x => String.fromUTF8! x.body)) (some "hello"))
  let p2 := parseResponse (bytesOf "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n3\r\nabc\r\n0\r\n\r\n")
  r := r.push (← expectEq "response chunked body" (p2.toOption.map (fun x => String.fromUTF8! x.body)) (some "abc"))
  let p3 := parseResponse (bytesOf "HTTP/1.0 404 Nope\r\nX-A: 1\r\n\r\nclose-delimited")
  r := r.push (← expectEq "response close-delimited" (p3.toOption.map (fun x => (x.status, String.fromUTF8! x.body))) (some (404, "close-delimited")))
  r := r.push (← expectEq "response header lookup" ((p3.toOption.bind (·.header? "x-a"))) (some "1"))
  -- 路由萬用字元與靜態檔案安全性
  r := r.push (← expectEq "wildcard captures rest of path" (matchPattern (parsePattern "/static/*path") ["static", "a", "b.js"]) (some [("path", "a/b.js")]))
  r := r.push (← expectEq "wildcard matches empty rest" (matchPattern (parsePattern "/static/*path") ["static"]) (some [("path", "")]))
  r := r.push (← expectEq "named param still works" (matchPattern (parsePattern "/u/:id") ["u", "7"]) (some [("id", "7")]))
  r := r.push (← expectEq "pattern mismatch" (matchPattern (parsePattern "/u/:id") ["x", "7"]) none)
  r := r.push (← expectEq "safe path: parent segment rejected" (safeRelPath? "../etc/passwd") none)
  r := r.push (← expectEq "safe path: inner parent rejected" (safeRelPath? "a/../b") none)
  r := r.push (← expectEq "safe path: empty -> index.html" (safeRelPath? "") (some "index.html"))
  r := r.push (← expectEq "safe path: trailing slash -> index" (safeRelPath? "dir/") (some "dir/index.html"))
  r := r.push (← expectEq "safe path: duplicate slashes collapsed" (safeRelPath? "a//b") (some "a/b"))
  r := r.push (← expectEq "safe path: backslash rejected" (safeRelPath? "a\\b") none)
  r := r.push (← expectEq "mime: css" (mimeType "x/y.css") "text/css; charset=utf-8")
  r := r.push (← expectEq "mime: unknown -> octet-stream" (mimeType "x.bin") "application/octet-stream")
  -- 表單解析（application/x-www-form-urlencoded）
  let formReq : Request :=
    { method := "POST"
      path := "/"
      query := ""
      version := "HTTP/1.1"
      headers := #[("content-type", "application/x-www-form-urlencoded")]
      body := bytesOf "a=1&b=x+y%21&c=k%3Dv" }
  r := r.push (← expectEq "form params decoded" formReq.formParams [("a", "1"), ("b", "x y!"), ("c", "k=v")])
  let nonForm : Request := { formReq with headers := #[("content-type", "application/json")] }
  r := r.push (← expectEq "non-form content-type yields no params" nonForm.formParams.isEmpty true)
  -- HTML 連結擷取
  let hrefs := extractHrefs "<a href=\"/x\">, <A HREF='y?a=1&amp;b=2'> <a href=bare>"
  r := r.push (← expectEq "extract href (quotes, case, entities)" hrefs #["/x", "y?a=1&b=2", "bare"])
  return r

/-- 即時測試：需要 tests/chunked_server.py 在 base 上執行。 -/
def liveTests (base : String) : IO (Array Bool) := do
  IO.eprintln "live: start"
  let mut r : Array Bool := #[]
  let plain : Options := { timeoutMs := 5000 }
  let chunked ← getText s!"{base}/chunked" plain
  r := r.push (← expectEq "live chunked body" chunked "hello chunked world")
  let redir ← get s!"{base}/redir" plain
  r := r.push (← expectEq "live 302 followed" (redir.url.path, redir.status) ("/chunked", 200))
  let redirRel ← get s!"{base}/redir-rel" plain
  r := r.push (← expectEq "live 301 relative location" (redirRel.url.path, redirRel.text) ("/chunked", "hello chunked world"))
  let echo ← post s!"{base}/echo" (bytesOf "ping-body") plain
  r := r.push (← expectEq "live POST body echoed" echo.text "ping-body")
  let noLen ← get s!"{base}/noclen" plain
  r := r.push (← expectEq "live close-delimited body" noLen.text "no length here")
  let capped ← get s!"{base}/loop" { plain with maxRedirects := 3 }
  r := r.push (← expectEq "maxRedirects stops redirect loop" (capped.status) 302)
  let timedOut ← (get s!"{base}/slow" { plain with timeoutMs := 500 }).toBaseIO
  r := r.push (← expectEq "slow response times out" timedOut.toOption.isSome false)
  let tooBig ← (get s!"{base}/big" { plain with maxBytes := 100000 }).toBaseIO
  r := r.push (← expectEq "maxBytes enforced" tooBig.toOption.isSome false)
  return r

/-- HTTPS 即時測試：到原生 TLS 伺服器的 /hello/https，信任自簽憑證 caPath。 -/
def httpsTests (base caPath : String) : IO (Array Bool) := do
  let r ← (get s!"{base}/hello/https" { timeoutMs := 5000, caFile := caPath }).toBaseIO
  match r with
  | .ok reply => return #[← expectEq "live https (native TLS)" reply.text "hello, https!"]
  | .error e =>
    IO.println s!"FAIL live https (native TLS): {e}"
    return #[false]

def main (args : List String) : IO UInt32 := do
  let mut all := (← unitTests)
  if let some base := args.head? then
    all := all ++ (← liveTests base)
  if let some httpsBase := args[1]? then
    let caPath := args[2]?.getD ""
    all := all ++ (← httpsTests httpsBase caPath)
  let failed := all.filter (fun ok => !ok) |>.size
  IO.println s!"{all.size} checks, {failed} failed"
  return (if failed == 0 then 0 else 1)
