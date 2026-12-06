import LeanWeb.Web.WebSocket
import LeanWeb.Web.Json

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
  | http (method : String) (pattern : List String) (middlewares : Array Middleware) (h : Handler)
  | ws (pattern : List String) (middlewares : Array Middleware) (h : WSHandler)

private def Route.addMiddlewares (r : Route) (ms : Array Middleware) : Route :=
  match r with
  | .http m pat old h => .http m pat (ms ++ old) h
  | .ws pat old h => .ws pat (ms ++ old) h

private def Route.prependSegs (r : Route) (segs : List String) : Route :=
  match r with
  | .http m pat ms h => .http m (segs ++ pat) ms h
  | .ws pat ms h => .ws (segs ++ pat) ms h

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
  { app with routes := app.routes.push (.http method (parsePattern pat) #[] h) }

def get (app : App) (pat : String) (h : Handler) : App := app.addRoute "GET" pat h
def post (app : App) (pat : String) (h : Handler) : App := app.addRoute "POST" pat h
def put (app : App) (pat : String) (h : Handler) : App := app.addRoute "PUT" pat h
def delete (app : App) (pat : String) (h : Handler) : App := app.addRoute "DELETE" pat h

def ws (app : App) (pat : String) (h : WSHandler) : App :=
  { app with routes := app.routes.push (.ws (parsePattern pat) #[] h) }

/-- 路由群組：`build` 收到一個空的子應用，其中註冊的路由會加上 `prefix`，
    並且 `build` 內以 `use` 註冊的中介層只套用到這些路由（可巢狀）。
    群組中介層套在全域中介層之內（全域在外層），且不會套用到 WebSocket 端點。 -/
def group (app : App) (pre : String) (build : App → App) : App :=
  let sub := build App.empty
  let segs := parsePattern pre
  let routes := sub.routes.map fun r =>
    Route.prependSegs (Route.addMiddlewares r sub.middlewares) segs
  { app with routes := app.routes ++ routes }

/-- 啟用 CORS：自動處理預檢請求（OPTIONS），並在回應加上 Access-Control-Allow-Origin。 -/
def cors (app : App) (origins : Array String) : App :=
  { app with corsOrigins := some origins }

def use (app : App) (m : Middleware) : App :=
  { app with middlewares := app.middlewares.push m }

end App

/-- 套用中介層：第一個註冊的在最外層。 -/
def applyMiddleware (app : App) (h : Handler) : Handler :=
  app.middlewares.foldr (fun m acc => m acc) h

/-- 執行 HTTP 處理器；`throwHttpError` 轉成統一格式的 JSON 錯誤，其餘例外轉為 500。 -/
def runHandler (h : Handler) (ctx : Ctx) : IO Response := do
  try
    h ctx
  catch e =>
    match parseHttpError e.toString with
    | some (status, code, message) =>
      return Response.error ctx.req.requestId status code message
    | none =>
      IO.eprintln s!"[leanweb] handler error: {e}"
      return Response.error ctx.req.requestId 500 (errorCodeOf 500) "Internal Server Error"

/-- 來源是否被允許（CORS）。 -/
def corsAllowed (origins : Array String) (origin : String) : Bool :=
  origins.contains "*" || origins.contains origin

/-- 依路由分派 HTTP 請求：404 找不到路徑，405 方法不符（錯誤也經過全域中介層）。 -/
def dispatchRoutes (app : App) (req : Request) : IO Response := do
  let segs := parsePattern req.path
  let mut allowed : Array String := #[]
  for r in app.routes do
    if let .http m pat ms h := r then
      if let some params := matchPattern pat segs then
        if m == req.method then
          let wrapped := applyMiddleware app (ms.foldr (fun m acc => m acc) h)
          return ← runHandler wrapped { req := req, params := params }
        allowed := allowed.push m
  let routeHandler (resp : Response) : Handler := fun _ => pure resp
  if allowed.size > 0 then
    let resp := (Response.error req.requestId 405 (errorCodeOf 405) "Method Not Allowed")
      |>.withHeader "allow" (", ".intercalate allowed.toList)
    return ← runHandler (applyMiddleware app (routeHandler resp)) { req := req, params := [] }
  return ← runHandler (applyMiddleware app (routeHandler
    (Response.error req.requestId 404 (errorCodeOf 404) "Not Found"))) { req := req, params := [] }

/-- 完整的 HTTP 分派：指派 request id、CORS 預檢與回應標頭，其餘交給路由。
    所有回應都會帶 `x-request-id`。 -/
def dispatchHTTP (app : App) (req0 : Request) : IO Response := do
  let id := trimStr ((req0.header? "x-request-id").getD "")
  let id ← if id.isEmpty then newRequestId else pure id
  let req := { req0 with requestId := id }
  let resp ← match app.corsOrigins with
  | none => dispatchRoutes app req
  | some origins =>
    let origin := (req.header? "origin").getD ""
    let allowed := !origin.isEmpty && corsAllowed origins origin
    let allowOrigin := if origins.contains "*" then "*" else origin
    let vary := ("vary", "origin")
    -- 預檢請求：OPTIONS + Access-Control-Request-Method
    if req.method == "OPTIONS" && (req.header? "access-control-request-method").isSome then
      if !allowed then
        pure (Response.error id 403 "cors_origin_not_allowed" "CORS origin not allowed")
      else
        let reqHeaders := (req.header? "access-control-request-headers").getD "content-type"
        pure { status := 204
               headers := #[("access-control-allow-origin", allowOrigin),
                             ("access-control-allow-methods", "GET, POST, PUT, DELETE, OPTIONS"),
                             ("access-control-allow-headers", reqHeaders),
                             ("access-control-max-age", "600"), vary] }
    else
      let resp ← dispatchRoutes app req
      if allowed then
        pure ((resp.withHeader "access-control-allow-origin" allowOrigin).withHeader vary.1 vary.2)
      else
        pure resp
  return resp.setHeader "x-request-id" id

/-- 找出與路徑相符的 WebSocket 端點。 -/
def findWS (app : App) (path : String) : Option (List (String × String) × WSHandler) :=
  let segs := parsePattern path
  app.routes.findSome? fun r =>
    match r with
    | .ws pat _ h => (matchPattern pat segs).map fun ps => (ps, h)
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
        let id ← newRequestId
        let resp := (Response.error id status (errorCodeOf status) (statusReason status))
          |>.setHeader "x-request-id" id
        conn.send (resp.serialize false)
        pure none
      s.setDeadline 0
      match reqOpt with
      | none => keepGoing := false
      | some req =>
        -- 填入連線層資訊：對端 IP 與是否 TLS
        let req := { req with peerIp := conn.peerAddr, secure := conn.tls.isSome }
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
