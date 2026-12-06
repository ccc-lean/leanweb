import LeanWeb
import Lean.Data.Json

/-! 完整的 Web 應用範例：留言板。
    - 靜態前端：`/`、`/static/*`（HTML、CSS、JS）
    - REST（fetch）：`GET/POST /api/messages`（JSON）；列表支援游標分頁
    - HTML 表單：`POST /guestbook`（application/x-www-form-urlencoded，成功後 303 重新導向）
    - WebSocket：`/ws`，連線後收到 hello，任何新訊息都會即時推播給所有客戶端
    - 健康檢查：`GET /api/health` -/

open LeanWeb Lean

/-- 留言（回應用）。`deriving ToJson` 自動產生 JSON 編碼。 -/
structure Message where
  id : Nat
  author : String
  text : String
  deriving ToJson, FromJson

/-- 新增留言的請求主體。`deriving FromJson` 自動解析 JSON；缺少欄位或型別錯誤會回 422。 -/
structure NewMessage where
  author : String
  text : String
  deriving FromJson

/-- 留言儲存的抽象介面。之後換成資料庫時，只需實作這三個函式，路由與 WebSocket 不必改動。 -/
structure MessageStore where
  /-- 新增一則留言（回傳含 id 的留言）。 -/
  add : String → String → IO Message
  /-- 游標分頁：取 id 小於 `before`（若有）的最新 `limit` 則，依由舊到新排列；
      第二個回傳值表示是否還有更舊的留言。 -/
  page : Nat → Option Nat → IO (Array Message × Bool)
  /-- 留言總數。 -/
  count : IO Nat

namespace MessageStore

/-- 記憶體實作（重新啟動後資料會消失）。 -/
def inMemory : IO MessageStore := do
  let msgs ← IO.mkRef (#[] : Array Message)
  let nextId ← IO.mkRef 1
  return {
    add := fun author text => do
      let id ← nextId.modifyGet fun n => (n, n + 1)
      let m : Message := { id := id, author := author, text := text }
      msgs.modify (·.push m)
      return m
    page := fun limit before => do
      let ms ← msgs.get
      let eligible := match before with
        | some b => ms.filter (fun (m : Message) => m.id < b)
        | none => ms
      let start := if eligible.size > limit then eligible.size - limit else 0
      return (eligible.extract start eligible.size, start > 0)
    count := do return (← msgs.get).size }

end MessageStore

/-- 追加式 JSON 日誌實作：每則留言一行，重新啟動時逐行還原。
    若最後一行不完整（例如寫入途中斷電），會被忽略並在 stderr 留下警告。 -/
def MessageStore.file (path : System.FilePath) : IO MessageStore := do
  if let some parent := path.parent then
    if !parent.toString.isEmpty then IO.FS.createDirAll parent
  let existing ← if ← path.pathExists then IO.FS.readFile path else pure ""
  let mut msgs : Array Message := #[]
  let mut nextId := 1
  for line in existing.splitOn "\n" do
    let line := trimStr line
    if line.isEmpty then continue
    match Json.parse line with
    | .ok j =>
      match fromJson? (α := Message) j with
      | .ok m =>
        msgs := msgs.push m
        nextId := max nextId (m.id + 1)
      | .error e => IO.eprintln s!"[leanweb] ignoring invalid message line ({e}): {line}"
    | .error e => IO.eprintln s!"[leanweb] ignoring malformed message line ({e}): {line}"
  let state ← Std.Mutex.new (msgs, nextId)
  return {
    add := fun author text => state.atomically do
      let (ms, n) ← get
      let m : Message := { id := n, author := author, text := text }
      IO.FS.withFile path .append fun h => h.putStr (Json.compress (toJson m) ++ "\n")
      set (ms.push m, n + 1)
      return m
    page := fun limit before => state.atomically do
      let (ms, _) ← get
      let eligible := match before with
        | some b => ms.filter (fun (m : Message) => m.id < b)
        | none => ms
      let start := if eligible.size > limit then eligible.size - limit else 0
      return (eligible.extract start eligible.size, start > 0)
    count := state.atomically do
      let (ms, _) ← get
      return ms.size }

structure Store where
  store : MessageStore
  hub : Hub
  metrics : Metrics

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
  let m ← st.store.add author text
  let event := Json.mkObj [("type", toJson "message"), ("message", toJson m)]
  st.hub.broadcast (Json.compress event)
  return m

def parseNewMessage (j : Json) : Except String (String × String) := do
  let nm ← fromJson? (α := NewMessage) j
  validate nm.author nm.text

/-- `limit` 參數：預設 50，範圍 1 到 200（超過上限會被截為 200）。 -/
def parseLimit (raw : Option String) : Except String Nat :=
  match raw with
  | none => .ok 50
  | some s =>
    match s.toNat? with
    | some 0 => .error "limit must be at least 1"
    | some n => .ok (min n 200)
    | none => .error "limit must be a number"

/-- `before` 參數：留言 id 游標，可省略。 -/
def parseBefore (raw : Option String) : Except String (Option Nat) :=
  match raw with
  | none => .ok none
  | some s =>
    match s.toNat? with
    | some n => .ok (some n)
    | none => .error "before must be a number"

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
  |>.use (structuredLogging (some st.metrics))
  |>.get "/" (fun c => serveFileConditional (System.FilePath.mk publicDir) c.req "index.html")
  |>.static "/static" publicDir
  |>.get "/metrics" (fun _ => do
      let ws ← st.hub.size
      let body ← Metrics.renderPrometheus st.metrics ws
      return Response.bytes body.toUTF8 "text/plain; version=0.0.4; charset=utf-8")
  |>.get "/api/health" (fun _ => do
      let n ← st.hub.size
      return Response.json (Json.mkObj [("ok", Lean.toJson true), ("clients", Lean.toJson n)]))
  |>.cors #["http://localhost:3000"]   -- CORS 白名單：前端在另一個來源（例如開發伺服器）時可呼叫 API
  |>.get "/api/messages" (fun c => do
      match parseLimit (c.req.queryParam? "limit"), parseBefore (c.req.queryParam? "before") with
      | .ok limit, .ok before =>
        let (items, hasMore) ← st.store.page limit before
        -- 下一頁的游標：本頁最舊的留言 id（items 由舊到新，第一筆最舊）
        let nextBefore : Option Nat := if hasMore then items[0]?.map (·.id) else none
        return Response.jsonOf (Json.mkObj [
          ("items", Lean.toJson items),
          ("hasMore", Lean.toJson hasMore),
          ("nextBefore", Lean.toJson nextBefore)])
      | .error e, _ | _, .error e =>
        return Response.json (Json.mkObj [("error", Lean.toJson e)]) 422)
  |>.post "/api/messages" (fun c => do
      match c.req.bodyAs NewMessage >>= fun nm => validate nm.author nm.text with
      | .error e => return Response.json (Json.mkObj [("error", Lean.toJson e)]) 422
      | .ok (a, t) =>
        let m ← addMessage st a t
        return Response.jsonOf (Json.mkObj [("id", Lean.toJson m.id)]) 201)
  |>.post "/guestbook" (fun c => do
      match validate ((c.req.formParam? "author").getD "") ((c.req.formParam? "text").getD "") with
      | .error e => return Response.html s!"<p>{e}</p><p><a href=\"/#guestbook\">返回</a></p>" 422
      | .ok (a, t) =>
        discard <| addMessage st a t
        return Response.redirect "/#guestbook")
  |>.ws "/ws" (fun _ ws => do
      let id ← st.hub.join ws
      let n ← st.hub.size
      let count ← st.store.count
      ws.sendText (Json.compress (Json.mkObj [("type", Lean.toJson "hello"), ("clients", Lean.toJson n), ("count", Lean.toJson count)]))
      try
        chatLoop st ws
      finally
        st.hub.leave id)

/-- 用法：webapp [連接埠=8080] [前端目錄=examples/webapp/public] [憑證PEM] [私鑰PEM]
    環境變數：`LEANWEB_*` 可覆寫所有設定；`LEANWEB_MESSAGES_FILE` 設定時改用持久化儲存。 -/
def main (args : List String) : IO Unit := do
  let port := ((args.headD "8080").toNat?.getD 8080).toUInt16
  let publicDir := args.getD 1 "examples/webapp/public"
  let metrics ← Metrics.new
  let messagesFile := (← IO.getEnv "LEANWEB_MESSAGES_FILE").getD ""
  let store ←
    if messagesFile.isEmpty then MessageStore.inMemory
    else MessageStore.file (System.FilePath.mk messagesFile)
  let st : Store := {
    store := store
    hub := ← Hub.new
    metrics := metrics }
  let base : ServerConfig := { tlsCertFile := args.getD 2 "", tlsKeyFile := args.getD 3 "" }
  let config : ServerConfig := {
    (← ServerConfig.fromEnv base) with
    onActiveConnections := some metrics.setActiveConnections }
  if !messagesFile.isEmpty then
    IO.println s!"[leanweb] messages file: {messagesFile}"
  (mkApp st publicDir).run port config
  IO.Process.exit 0
