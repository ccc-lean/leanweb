import LeanWeb.Web.WebSocket

namespace LeanWeb

/-- 請求上下文：請求與路徑參數（例如 `/users/:id` 中的 id）。 -/
structure Ctx where
  req : Request
  params : List (String × String)

namespace Ctx

def param? (c : Ctx) (name : String) : Option String :=
  (c.params.find? (·.1 == name)).map (·.2)

end Ctx

abbrev Handler := Ctx → IO Response
abbrev WSHandler := Ctx → WSConn → IO Unit
abbrev Middleware := Handler → Handler

/-- 路由：HTTP 端點或 WebSocket 端點。 -/
inductive Route where
  | http (method : String) (pattern : List String) (h : Handler)
  | ws (pattern : List String) (h : WSHandler)

def parsePattern (p : String) : List String :=
  (p.splitOn "/").filter (!·.isEmpty)

/-- 比對路徑段。`:name` 擷取單一段；`*name` 擷取剩餘所有段（以 `/` 連接，可用於靜態檔案）。 -/
def matchPattern : List String → List String → Option (List (String × String))
  | [], [] => some []
  | p :: ps, ss =>
    if p.startsWith "*" then
      some [(strOfChars (p.toList.drop 1), urlDecode ("/".intercalate ss))]
    else
      match ss with
      | [] => none
      | s :: rest =>
        if p.startsWith ":" then
          (matchPattern ps rest).map fun r => (strOfChars (p.toList.drop 1), urlDecode s) :: r
        else if p == s then matchPattern ps rest
        else none
  | [], _ :: _ => none

/-- 應用程式：路由表與全域中介層（先註冊者在外層）。 -/
structure App where
  routes : Array Route := #[]
  middlewares : Array Middleware := #[]
  /-- CORS 允許的來源（"*" 表示任意來源）；none 表示不啟用 CORS。 -/
  corsOrigins : Option (Array String) := none

namespace App

def empty : App := {}

def addRoute (app : App) (method pat : String) (h : Handler) : App :=
  { app with routes := app.routes.push (.http method (parsePattern pat) h) }

def get (app : App) (pat : String) (h : Handler) : App := app.addRoute "GET" pat h
def post (app : App) (pat : String) (h : Handler) : App := app.addRoute "POST" pat h
def put (app : App) (pat : String) (h : Handler) : App := app.addRoute "PUT" pat h
def delete (app : App) (pat : String) (h : Handler) : App := app.addRoute "DELETE" pat h

def ws (app : App) (pat : String) (h : WSHandler) : App :=
  { app with routes := app.routes.push (.ws (parsePattern pat) h) }

/-- 啟用 CORS：自動處理預檢請求（OPTIONS），並在回應加上 Access-Control-Allow-Origin。 -/
def cors (app : App) (origins : Array String) : App :=
  { app with corsOrigins := some origins }

def use (app : App) (m : Middleware) : App :=
  { app with middlewares := app.middlewares.push m }

end App

/-- 套用中介層：第一個註冊的在最外層。 -/
def applyMiddleware (app : App) (h : Handler) : Handler :=
  app.middlewares.foldr (fun m acc => m acc) h

/-- 執行 HTTP 處理器；未捕捉的例外轉為 500。 -/
def runHandler (h : Handler) (ctx : Ctx) : IO Response := do
  try
    h ctx
  catch e =>
    IO.eprintln s!"[leanweb] handler error: {e}"
    return Response.text "500 Internal Server Error" 500

/-- 來源是否被允許（CORS）。 -/
def corsAllowed (origins : Array String) (origin : String) : Bool :=
  origins.contains "*" || origins.contains origin

/-- 依路由分派 HTTP 請求：404 找不到路徑，405 方法不符。 -/
def dispatchRoutes (app : App) (req : Request) : IO Response := do
  let segs := parsePattern req.path
  let mut allowed : Array String := #[]
  for r in app.routes do
    if let .http m pat h := r then
      if let some params := matchPattern pat segs then
        if m == req.method then
          return ← runHandler (applyMiddleware app h) { req := req, params := params }
        allowed := allowed.push m
  if allowed.size > 0 then
    return (Response.text "405 Method Not Allowed" 405).withHeader "allow" (", ".intercalate allowed.toList)
  return Response.text "404 Not Found" 404

/-- 完整的 HTTP 分派：CORS 預檢與回應標頭，其餘交給路由。 -/
def dispatchHTTP (app : App) (req : Request) : IO Response := do
  match app.corsOrigins with
  | none => dispatchRoutes app req
  | some origins =>
    let origin := (req.header? "origin").getD ""
    let allowed := !origin.isEmpty && corsAllowed origins origin
    let allowOrigin := if origins.contains "*" then "*" else origin
    let vary := ("vary", "origin")
    -- 預檢請求：OPTIONS + Access-Control-Request-Method
    if req.method == "OPTIONS" && (req.header? "access-control-request-method").isSome then
      if !allowed then
        return Response.text "403 CORS origin not allowed" 403
      let reqHeaders := (req.header? "access-control-request-headers").getD "content-type"
      return { status := 204
               headers := #[("access-control-allow-origin", allowOrigin),
                             ("access-control-allow-methods", "GET, POST, PUT, DELETE, OPTIONS"),
                             ("access-control-allow-headers", reqHeaders),
                             ("access-control-max-age", "600"), vary] }
    let resp ← dispatchRoutes app req
    if allowed then
      return (resp.withHeader "access-control-allow-origin" allowOrigin).withHeader vary.1 vary.2
    return resp

/-- 找出與路徑相符的 WebSocket 端點。 -/
def findWS (app : App) (path : String) : Option (List (String × String) × WSHandler) :=
  let segs := parsePattern path
  app.routes.findSome? fun r =>
    match r with
    | .ws pat h => (matchPattern pat segs).map fun ps => (ps, h)
    | _ => none

/-- WebSocket 的寫入迴圈：從佇列取出訊框送出；寫入失敗或佇列關閉時結束並關閉佇列。 -/
partial def runWriter (conn : Conn) (outbox : Outbox) : IO Unit := do
  match ← outbox.pop with
  | none => pure ()
  | some frame =>
    try
      conn.send frame
      runWriter conn outbox
    catch _ =>
      outbox.close

/-- 處理一條連線：HTTP keep-alive 迴圈，遇到 WebSocket 升級則切換協定。 -/
def handleConn (app : App) (config : ServerConfig) (conn : Conn) : IO Unit := do
  let s ← Stream.new conn config.idleTimeoutMs
  -- 不論正常結束或例外（例如串流中途客戶端斷線），都確保關閉連線
  try
    let mut keepGoing := true
    while keepGoing do
      -- 讀取一個請求的整段時間受 requestTimeoutMs 限制（慢速請求會被關閉）
      s.setDeadline config.requestTimeoutMs
      let reqOpt ← try
        readRequest s
      catch e =>
        -- 錯誤訊息以三位數狀態碼開頭（見 parseRequestHead / checkFraming）
        let msg := e.toString
        let status := ((strOfChars (msg.toList.take 3)).toNat?).getD 400
        IO.eprintln s!"[leanweb] bad request ({status}): {msg}"
        conn.send ((Response.text (statusReason status) status).serialize false)
        pure none
      s.setDeadline 0
      match reqOpt with
      | none => keepGoing := false
      | some req =>
        if isWebSocketUpgrade req then
          match findWS app req.path, req.header? "sec-websocket-key" with
          | some (params, h), some key =>
            let outbox ← Outbox.new config.wsOutboxLimit
            let ws ← WSConn.handshake { s with idleMs := config.wsIdleTimeoutMs } key outbox
            -- writer 執行緒：唯一負責把訊框寫入 socket 的地方（讀取仍在本執行緒）
            let writer ← IO.asTask (prio := .dedicated) (runWriter conn outbox)
            try
              h { req := req, params := params } ws
            catch e =>
              IO.eprintln s!"[leanweb] websocket error: {e}"
            outbox.close
            let _ ← IO.wait writer
            keepGoing := false
          | _, _ =>
            conn.send ((Response.text "404 Not Found" 404).serialize false)
            keepGoing := false
        else
          let resp ← dispatchHTTP app req
          sendResponse conn resp req.keepAlive
          -- 串流回應以 chunked 送出並在結束後關閉連線
          if !req.keepAlive || resp.stream.isSome then keepGoing := false
  finally
    conn.close

/-- 在 `host:port` 上啟動伺服器。 -/
def App.run (app : App) (port : UInt16) (config : ServerConfig := {})
    (host : Std.Net.IPv4Addr := Std.Net.IPv4Addr.ofParts 127 0 0 1) : IO Unit :=
  serve port (handleConn app config) config host

end LeanWeb
