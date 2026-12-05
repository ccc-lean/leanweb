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
  |>.get "/search" (fun c => pure (Response.text s!"q={(c.req.queryParam? "q").getD ""}"))
  |>.post "/echo" (fun c => pure (Response.bytes c.req.body "application/octet-stream"))
  |>.ws "/ws" (fun _ ws => echoLoop ws)

/-- 用法：demo [連接埠] [HTTP 閒置逾時 ms] [最大連線數] [WebSocket 閒置逾時 ms] -/
def main (args : List String) : IO Unit := do
  let nat (i : Nat) (d : Nat) : Nat := ((args.getD i "").toNat?).getD d
  let port := (nat 0 8080).toUInt16
  let config : ServerConfig := {
    idleTimeoutMs := nat 1 30000
    maxConnections := nat 2 1024
    wsIdleTimeoutMs := nat 3 300000 }
  app.run port config
