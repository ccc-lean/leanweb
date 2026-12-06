import LeanWeb

open LeanWeb

def indexHtml : String :=
"<!doctype html><html><head><meta charset=\"utf-8\"><title>leanweb</title></head><body>
<h1>leanweb</h1>
<p><a href=\"/hello/world\">/hello/world</a></p>
<input id=\"msg\" value=\"hi\"><button onclick=\"send()\">send</button>
<pre id=\"log\"></pre>
<script>
const ws = new WebSocket('ws://' + location.host + '/ws');
ws.onmessage = e => document.getElementById('log').textContent += 'echo: ' + e.data + '\\n';
function send() { ws.send(document.getElementById('msg').value); }
</script></body></html>"

/-- 供爬蟲使用的頁面：互相連結，並含一個外部連結（爬蟲預設不應追蹤）。 -/
def pageHtml (n : Nat) : String :=
  s!"<html><head><title>page {n}</title></head><body><h1>page {n}</h1>
<a href=\"/page/{n + 1}\">next</a>
<a HREF='/page/{2 * n}'>double</a>
<a href=\"/hello/x?y=1#frag\">hello</a>
<a href=\"https://example.org/external\">external</a>
</body></html>"

/-- 中介層：記錄每個請求與狀態碼。 -/
def logging : Middleware := fun next ctx => do
  let r ← next ctx
  IO.println s!"{ctx.req.method} {ctx.req.path} -> {r.status}"
  return r

/-- WebSocket 回顯迴圈。 -/
partial def echoLoop (ws : WSConn) : IO Unit := do
  match ← ws.recv with
  | none => pure ()
  | some (.text s) =>
    ws.sendText s
    echoLoop ws
  | some (.binary b) =>
    ws.sendBinary b
    echoLoop ws

def app : App :=
  App.empty
  |>.use logging
  |>.get "/" (fun _ => pure (Response.html indexHtml))
  |>.get "/hello/:name" (fun c => pure (Response.text s!"hello, {(c.param? "name").getD "?"}!"))
  |>.get "/page/:n" (fun c =>
    let n := ((c.param? "n").bind String.toNat?).getD 1
    if n > 500 then pure (Response.text "not found" 404)
    else pure (Response.html (pageHtml n)))
  |>.get "/search" (fun c => pure (Response.text s!"q={(c.req.queryParam? "q").getD ""}"))
  |>.get "/stream" (fun _ => pure (Response.streaming fun w => do
    for part in ["alpha", "beta", "gamma"] do
      w.write part.toUTF8
      IO.sleep 50))
  |>.get "/sse" (fun _ => pure (Response.sse fun w => do
    for i in [0:5] do
      w.write s!"data: tick {i}\n\n".toUTF8
      IO.sleep 100
    w.write "event: done\ndata: bye\n\n".toUTF8))
  |>.post "/echo" (fun c => pure (Response.bytes c.req.body "application/octet-stream"))
  |>.ws "/ws" (fun _ ws => echoLoop ws)

/-- 用法：demo [連接埠] [HTTP 閒置 ms] [最大連線數] [WebSocket 閒置 ms] [憑證 PEM] [私鑰 PEM]
    提供憑證與私鑰時以 HTTPS/WSS 提供服務（由 Rust 的 rustls 處理 TLS）。 -/
def main (args : List String) : IO Unit := do
  let nat (i : Nat) (d : Nat) : Nat := ((args.getD i "").toNat?).getD d
  let port := (nat 0 8080).toUInt16
  let envNat (name : String) (d : Nat) : IO Nat := do
    return ((← IO.getEnv name).bind String.toNat?).getD d
  let config : ServerConfig := {
    idleTimeoutMs := nat 1 30000
    maxConnections := nat 2 1024
    wsIdleTimeoutMs := nat 3 300000
    tlsCertFile := args.getD 4 ""
    tlsKeyFile := args.getD 5 ""
    requestTimeoutMs := ← envNat "LEANWEB_REQUEST_TIMEOUT_MS" 30000
    shutdownTimeoutMs := ← envNat "LEANWEB_SHUTDOWN_TIMEOUT_MS" 10000 }
  app.run port config
  -- 排空完成（或逾時）後強制結束，避免仍在阻塞的背景執行緒拖住程序
  IO.Process.exit 0
