import LeanWeb
import Lean.Data.Json

/-! 完整的 Web 應用範例：留言板。
    - 靜態前端：`/`、`/static/*`（HTML、CSS、JS）
    - REST（fetch）：`GET/POST /api/messages`（JSON）
    - HTML 表單：`POST /guestbook`（application/x-www-form-urlencoded，成功後 303 重新導向）
    - WebSocket：`/ws`，連線後收到 hello，任何新訊息都會即時推播給所有客戶端
    - 健康檢查：`GET /api/health` -/

open LeanWeb Lean

structure Message where
  id : Nat
  author : String
  text : String

def Message.toJson (m : Message) : Json :=
  Json.mkObj [("id", Lean.toJson m.id), ("author", Lean.toJson m.author), ("text", Lean.toJson m.text)]

structure Store where
  msgs : IO.Ref (Array Message)
  nextId : IO.Ref Nat
  hub : Hub

/-- 驗證作者與內容（去除首尾空白後不得為空，且有長度上限）。 -/
def validate (author text : String) : Except String (String × String) := do
  let a := trimStr author
  let t := trimStr text
  if a.isEmpty then throw "author is required"
  if t.isEmpty then throw "text is required"
  if a.length > 40 then throw "author is too long"
  if t.length > 500 then throw "text is too long"
  return (a, t)

/-- 新增一則訊息，並推播給所有 WebSocket 客戶端。 -/
def addMessage (st : Store) (author text : String) : IO Message := do
  let id ← st.nextId.modifyGet fun n => (n, n + 1)
  let m : Message := { id := id, author := author, text := text }
  st.msgs.modify (·.push m)
  let event := Json.mkObj [("type", toJson "message"), ("message", m.toJson)]
  st.hub.broadcast (Json.compress event)
  return m

def parseNewMessage (j : Json) : Except String (String × String) := do
  let author ← j.getObjValAs? String "author"
  let text ← j.getObjValAs? String "text"
  validate author text

def logging : Middleware := fun next ctx => do
  let r ← next ctx
  IO.println s!"{ctx.req.method} {ctx.req.path} -> {r.status}"
  return r

/-- WebSocket 迴圈：收到的文字訊息（JSON {author,text}）會被存入並廣播。 -/
partial def chatLoop (st : Store) (ws : WSConn) : IO Unit := do
  match ← ws.recv with
  | none => pure ()
  | some (.text raw) =>
    match Json.parse raw >>= parseNewMessage with
    | .ok (a, t) => discard <| addMessage st a t
    | .error e => ws.sendText (Json.compress (Json.mkObj [("type", toJson "error"), ("message", toJson e)]))
    chatLoop st ws
  | some (.binary _) =>
    ws.sendText (Json.compress (Json.mkObj [("type", toJson "error"), ("message", toJson "binary frames are not supported")]))
    chatLoop st ws

def mkApp (st : Store) (publicDir : String) : App :=
  App.empty
  |>.use logging
  |>.get "/" (fun _ => serveFile (System.FilePath.mk publicDir) "index.html")
  |>.static "/static" publicDir
  |>.get "/api/health" (fun _ => do
      let n ← st.hub.size
      return Response.json (Json.mkObj [("ok", Lean.toJson true), ("clients", Lean.toJson n)]))
  |>.get "/api/messages" (fun _ => do
      let ms ← st.msgs.get
      return Response.json (Json.arr (ms.map Message.toJson)))
  |>.post "/api/messages" (fun c => do
      match c.req.json? >>= parseNewMessage with
      | .error e => return Response.json (Json.mkObj [("error", Lean.toJson e)]) 422
      | .ok (a, t) =>
        let m ← addMessage st a t
        return Response.json (Json.mkObj [("id", Lean.toJson m.id)]) 201)
  |>.post "/guestbook" (fun c => do
      match validate ((c.req.formParam? "author").getD "") ((c.req.formParam? "text").getD "") with
      | .error e => return Response.html s!"<p>{e}</p><p><a href=\"/#guestbook\">返回</a></p>" 422
      | .ok (a, t) =>
        discard <| addMessage st a t
        return Response.redirect "/#guestbook")
  |>.ws "/ws" (fun _ ws => do
      let id ← st.hub.join ws
      let n ← st.hub.size
      let count := (← st.msgs.get).size
      ws.sendText (Json.compress (Json.mkObj [("type", Lean.toJson "hello"), ("clients", Lean.toJson n), ("count", Lean.toJson count)]))
      try
        chatLoop st ws
      finally
        st.hub.leave id)

/-- 用法：webapp [連接埠=8080] [前端目錄=examples/webapp/public] [憑證PEM] [私鑰PEM] -/
def main (args : List String) : IO Unit := do
  let port := ((args.headD "8080").toNat?.getD 8080).toUInt16
  let publicDir := args.getD 1 "examples/webapp/public"
  let st : Store := {
    msgs := ← IO.mkRef #[]
    nextId := ← IO.mkRef 1
    hub := ← Hub.new }
  let config : ServerConfig := { tlsCertFile := args.getD 2 "", tlsKeyFile := args.getD 3 "" }
  (mkApp st publicDir).run port config
