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
  session : SessionConfig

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

/-- 留言 API 的 OpenAPI 文件。 -/
def apiDocs : Array RouteDoc :=
  #[ { method := "GET", pattern := "/api/messages", op := {
         summary := some "留言列表（游標分頁）",
         tags := #["messages"],
         parameters := #[ { name := "limit", required := false, schema := toJson "integer",
                            description := some "每頁筆數（1 到 200，預設 50）" },
                           { name := "before", required := false, schema := toJson "integer",
                             description := some "游標：只取 id 小於此值的留言" } ],
         responses := #[ (200, { description := "留言列表",
                                 schema := some (Json.mkObj [("type", toJson "object"),
                                   ("properties", Json.mkObj [("items", toJson "array"),
                                     ("hasMore", toJson "boolean"), ("nextBefore", toJson "integer")])]) }) ] } },
     { method := "POST", pattern := "/api/messages", op := {
         summary := some "新增留言",
         tags := #["messages"],
         requestBody := some ("application/json", Json.mkObj [("type", toJson "object"),
           ("required", toJson #["author", "text"]),
           ("properties", Json.mkObj [("author", toJson "string"), ("text", toJson "string")])]),
         responses := #[ (201, { description := "已建立，回傳新留言的 id" }),
                         (422, { description := "輸入驗證失敗（統一錯誤格式）" }) ] } } ]

/-- 範例應用的可選元件（由環境變數決定）。 -/
structure AppOptions where
  rateLimiter : Option RateLimiter := none
  trustedProxies : Array String := #[]
  hstsMaxAgeSec : Option Nat := none
  csp : Option String := none

def mkApp (st : Store) (publicDir : String) (opts : AppOptions) : App :=
  let secHeaders : SecurityHeadersConfig := {
    nosniff := true
    hstsMaxAgeSec := opts.hstsMaxAgeSec
    contentSecurityPolicy := opts.csp }
  let api : App :=
    App.empty
    |>.use (structuredLogging (some st.metrics))
    |>.use (securityHeaders secHeaders)
    |>.use (match opts.rateLimiter with
      | some rl => RateLimiter.middleware rl
      | none => fun next ctx => next ctx)
    |>.get "/" (fun c => serveFileConditional (System.FilePath.mk publicDir) c.req "index.html")
    |>.static "/static" publicDir
    |>.get "/metrics" (fun _ => do
        let ws ← st.hub.size
        let body ← Metrics.renderPrometheus st.metrics ws
        return Response.bytes body.toUTF8 "text/plain; version=0.0.4; charset=utf-8")
    |>.get "/api/health" (fun c => do
        let n ← st.hub.size
        return Response.json (Json.mkObj [
          ("ok", Lean.toJson true), ("clients", Lean.toJson n),
          ("client_ip", toJson (c.req.clientIp opts.trustedProxies)),
          ("scheme", toJson (c.req.scheme opts.trustedProxies))]))
    |>.cors #["http://localhost:3000"]   -- CORS 白名單：前端在另一個來源（例如開發伺服器）時可呼叫 API
    |>.get "/api/messages" (fun c => do
        let limit ← Ctx.queryOr Nat c "limit" 50
        if limit == 0 then throwHttpError 422 "invalid_query" "limit must be at least 1"
        let limit := min limit 200
        let before ← Ctx.queryOpt Nat c "before"
        let (items, hasMore) ← st.store.page limit before
        -- 下一頁的游標：本頁最舊的留言 id（items 由舊到新，第一筆最舊）
        let nextBefore : Option Nat := if hasMore then items[0]?.map (·.id) else none
        return Response.jsonOf (Json.mkObj [
          ("items", Lean.toJson items),
          ("hasMore", Lean.toJson hasMore),
          ("nextBefore", Lean.toJson nextBefore)])
      )
    |>.post "/api/messages" (fun c => do
        let nm ← c.req.requireBody NewMessage
        match validate nm.author nm.text with
        | .error e => throwHttpError 422 "invalid_input" e
        | .ok (a, t) =>
          let m ← addMessage st a t
          return Response.jsonOf (Json.mkObj [("id", Lean.toJson m.id)]) 201)
    |>.post "/guestbook" (fun c => do
        match validate ((c.req.formParam? "author").getD "") ((c.req.formParam? "text").getD "") with
        | .error e => throwHttpError 422 "invalid_input" e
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
    -- 路由群組：/api/session 與 /api/session/protected 共用 CSRF 中介層
    |>.group "/api" (fun g =>
        g
        |>.use (csrfProtected st.session)
        |>.get "/session" (fun c => do
            let existing ← Session.load st.session c.req
            let user := match existing with
              | some j => (j.getObjValAs? String "user").toOption.getD "guest"
              | none => "guest"
            let data ← Session.newPayload [("user", toJson user)]
            let csrf := match data.find? (fun p => p.1 == "_csrf") with
              | some (_, v) => (v.getStr?.toOption.getD "")
              | none => ""
            return ← Session.save st.session data
              (Response.jsonOf (Json.mkObj [("user", toJson user), ("csrf_token", toJson csrf)])))
        |>.post "/session/protected" (fun c => do
            -- CSRF 已由群組中介層驗證
            let user := match ← Session.load st.session c.req with
              | some j => (j.getObjValAs? String "user").toOption.getD "anonymous"
              | none => "anonymous"
            return Response.jsonOf (Json.mkObj [("ok", Lean.toJson true), ("user", toJson user)]))
        |>.get "/boom" (fun _ => do
            -- 測試用：未捕捉的例外應變成統一格式的 500
            throw (IO.userError "boom")))
  let base : App :=
    api
    |>.get "/openapi.json" (fun _ =>
        pure (Response.json (openApiJson
          { title := "leanweb guestbook", version := "1.4.0",
            description := some "留言板範例 API" } api apiDocs #["http://127.0.0.1:8080"])))
    |>.get "/docs" (fun _ => pure (OpenApi.ui "/openapi.json"))
  base

/-- 用法：webapp [連接埠=8080] [前端目錄=examples/webapp/public] [憑證PEM] [私鑰PEM]
    環境變數：`LEANWEB_*` 可覆寫所有設定；`LEANWEB_MESSAGES_FILE` 設定時改用持久化儲存。 -/
private def hexVal (c : Char) : Option Nat :=
  match c.toLower with
  | '0' => some 0 | '1' => some 1 | '2' => some 2 | '3' => some 3 | '4' => some 4
  | '5' => some 5 | '6' => some 6 | '7' => some 7 | '8' => some 8 | '9' => some 9
  | 'a' => some 10 | 'b' => some 11 | 'c' => some 12 | 'd' => some 13 | 'e' => some 14 | 'f' => some 15
  | _ => none

/-- 十六進位字串轉位元組（`LEANWEB_SESSION_SECRET` 用）。 -/
def hexToBytes? (s : String) : Option ByteArray := Id.run do
  let cs := s.toList
  if cs.length % 2 == 1 then return none
  let mut out := ByteArray.empty
  let mut i := 0
  while i + 1 < cs.length + 1 && i < cs.length do
    match hexVal cs[i]!, hexVal cs[i + 1]! with
    | some hi, some lo =>
      out := out.push ((hi * 16 + lo).toUInt8)
      i := i + 2
    | _, _ => return none
  return out

def main (args : List String) : IO Unit := do
  let port := ((args.headD "8080").toNat?.getD 8080).toUInt16
  let publicDir := args.getD 1 "examples/webapp/public"
  let metrics ← Metrics.new
  let messagesFile := (← IO.getEnv "LEANWEB_MESSAGES_FILE").getD ""
  let store ←
    if messagesFile.isEmpty then MessageStore.inMemory
    else MessageStore.file (System.FilePath.mk messagesFile)
  -- session secret：環境變數提供十六進位字串；未設定時每次啟動產生新的（重啟後 session 失效）
  let secretHex := (← IO.getEnv "LEANWEB_SESSION_SECRET").getD ""
  let secret ←
    if secretHex.isEmpty then do
      IO.eprintln "[leanweb] LEANWEB_SESSION_SECRET not set; using a random per-process secret (sessions reset on restart)"
      IO.getRandomBytes 32
    else
      match hexToBytes? secretHex with
      | some bs => pure bs
      | none => do
        IO.eprintln "[leanweb] LEANWEB_SESSION_SECRET is not valid hex; using a random secret"
        IO.getRandomBytes 32
  let st : Store := {
    store := store
    hub := ← Hub.new
    metrics := metrics
    session := { secret := secret } }
  -- 可信代理：逗號分隔的 IPv4
  let trustedProxies ←
    match ← IO.getEnv "LEANWEB_TRUSTED_PROXIES" with
    | none => pure #[]
    | some raw =>
      match parseTrustedProxies? raw with
      | some arr => pure arr
      | none => do
        IO.eprintln "[leanweb] LEANWEB_TRUSTED_PROXIES is not a comma-separated list of IPv4 addresses; ignoring"
        pure #[]
  -- 限流：`capacity,refillPerSec`（例如 60,1）；未設定時不限流
  let rateLimiter ←
    match ← IO.getEnv "LEANWEB_RATE_LIMIT" with
    | none => pure none
    | some raw =>
      match raw.splitOn "," with
      | [cap, refill] =>
        match trimStr cap |>.toNat?, trimStr refill |>.toNat? with
        | some c, some r => some <$> RateLimiter.new { capacity := c, refillPerSec := r, trustedProxies := trustedProxies }
        | _, _ =>
          IO.eprintln "[leanweb] LEANWEB_RATE_LIMIT must be `capacity,refillPerSec`; ignoring"
          pure none
      | _ =>
        IO.eprintln "[leanweb] LEANWEB_RATE_LIMIT must be `capacity,refillPerSec`; ignoring"
        pure none
  let hstsMaxAgeSec := (← IO.getEnv "LEANWEB_HSTS_MAX_AGE").bind String.toNat?
  let csp ← IO.getEnv "LEANWEB_CSP"
  let opts : AppOptions := {
    rateLimiter := rateLimiter
    trustedProxies := trustedProxies
    hstsMaxAgeSec := hstsMaxAgeSec
    csp := csp }
  let base : ServerConfig := { tlsCertFile := args.getD 2 "", tlsKeyFile := args.getD 3 "" }
  let config : ServerConfig := {
    (← ServerConfig.fromEnv base) with
    onActiveConnections := some metrics.setActiveConnections }
  if !messagesFile.isEmpty then
    IO.println s!"[leanweb] messages file: {messagesFile}"
  (mkApp st publicDir opts).run port config
  IO.Process.exit 0
