import LeanWeb.App
import LeanWeb.Web.Json
import LeanWeb.Web.Observability
import LeanWeb.Crypto.SHA256
import LeanWeb.Crypto.Base64
import Std.Time

/-! 簽章 cookie 的 session 與 CSRF 保護。
    Cookie 值是 `base64url(payload) + "." + base64url(HMAC-SHA256(secret, payload))`；
    payload 是 JSON，含 `_exp`（過期時間，Unix 秒）與 `_csrf`（CSRF token）。
    這是無狀態的 session：伺服器端不儲存任何資料，改資料就是重發一次 cookie。 -/

namespace LeanWeb
open Lean LeanWeb.Crypto

/-- Session 設定。`secret` 建議由環境變數提供（32 位元組以上）。 -/
structure SessionConfig where
  secret : ByteArray
  cookieName : String := "leanweb_session"
  maxAgeSec : Nat := 86400
  path : String := "/"
  sameSite : String := "Lax"
  /-- 仅 HTTPS 傳送；本機以 HTTP 測試時設 false。 -/
  secure : Bool := false

/-- 目前時間的 Unix 秒數。 -/
def Session.nowSec : IO Nat := do
  return (toString (← Std.Time.Timestamp.now)).toNat?.getD 0

private def constEq (a b : String) : Bool := Id.run do
  -- 逐字元累積差異，避免提早結束造成的計時側通道
  let ca := (a ++ b).toList
  let cb := (b ++ a).toList
  let mut diff := 0
  for i in [0:ca.length] do
    if i < cb.length && ca[i]! != cb[i]! then diff := diff + 1
  return diff == 0

private def sign (cfg : SessionConfig) (payloadB64 : String) : String :=
  base64UrlEncode (hmacSha256 cfg.secret payloadB64.toUTF8)

namespace Session

/-- 把使用者資料編碼成 Set-Cookie 的值（自動覆寫 `_exp`）。 -/
def encode (cfg : SessionConfig) (data : List (String × Json)) (expSec? : Option Nat := none) : IO String := do
  let now ← nowSec
  let exp := match expSec? with
    | some e => e
    | none => now + cfg.maxAgeSec
  let payload := Json.mkObj (data.filter (fun p => p.1 != "_exp") ++ [("_exp", toJson exp)])
  let payloadB64 := base64UrlEncode (Json.compress payload).toUTF8
  return payloadB64 ++ "." ++ sign cfg payloadB64

/-- 驗證並解析請求帶來的 session cookie；簽章不符或已過期回傳 none。 -/
def load (cfg : SessionConfig) (req : Request) : IO (Option Json) := do
  let some raw := req.cookie? cfg.cookieName | return none
  match raw.splitOn "." with
  | [payloadB64, sig] =>
    if !constEq (sign cfg payloadB64) sig then return none
    let some bytes := base64UrlDecode payloadB64 | return none
    let some text := String.fromUTF8? bytes | return none
    let some j := (Json.parse text).toOption | return none
    let exp := (j.getObjValAs? Nat "_exp").toOption.getD 0
    if exp <= (← nowSec) then return none
    return some j
  | _ => return none

/-- 取得 session 的 CSRF token。 -/
def csrfToken? (j : Json) : Option String :=
  (j.getObjValAs? String "_csrf").toOption

/-- 產生含隨機 `_csrf` 的 session 資料。 -/
def newPayload (data : List (String × Json)) : IO (List (String × Json)) := do
  let csrf ← newRequestId
  return data ++ [("_csrf", toJson csrf)]

/-- 在回應加上 Set-Cookie（`HttpOnly`；`Secure` 依設定）。 -/
def save (cfg : SessionConfig) (data : List (String × Json)) (resp : Response)
    (expSec? : Option Nat := none) : IO Response := do
  let value ← encode cfg data expSec?
  let flags := if cfg.secure then "; Secure" else ""
  return resp.withHeader "set-cookie"
    s!"{cfg.cookieName}={value}; Path={cfg.path}; Max-Age={cfg.maxAgeSec}; HttpOnly; SameSite={cfg.sameSite}{flags}"

/-- 清除 session cookie。 -/
def clear (cfg : SessionConfig) (resp : Response) : Response :=
  resp.withHeader "set-cookie"
    s!"{cfg.cookieName}=; Path={cfg.path}; Max-Age=0; HttpOnly; SameSite={cfg.sameSite}"

end Session

/-- CSRF 中介層：對會改變狀態的方法（POST/PUT/PATCH/DELETE）要求有效的 session，
    並比對 `x-csrf-token` 標頭或 `_csrf` 表單欄位與 session 內的 token。
    沒有 session 的修改請求直接回 403。 -/
def csrfProtected (cfg : SessionConfig) : Middleware := fun next ctx => do
  let mutating := ctx.req.method == "POST" || ctx.req.method == "PUT"
    || ctx.req.method == "PATCH" || ctx.req.method == "DELETE"
  if !mutating then return ← next ctx
  let some sess ← Session.load cfg ctx.req |
    return Response.error ctx.req.requestId 403 "csrf_missing_session" "valid session required"
  let some expected := Session.csrfToken? sess |
    return Response.error ctx.req.requestId 403 "csrf_no_token" "session has no CSRF token"
  let provided := match ctx.req.header? "x-csrf-token" with
    | some v => some v
    | none => ctx.req.formParam? "_csrf"
  match provided with
  | some v =>
    if constEq v expected then next ctx
    else return Response.error ctx.req.requestId 403 "csrf_invalid" "CSRF token mismatch"
  | none => return Response.error ctx.req.requestId 403 "csrf_missing" "CSRF token required"

end LeanWeb
