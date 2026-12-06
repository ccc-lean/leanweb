import LeanWeb.Web.Http
import Lean.Data.Json

namespace LeanWeb
open Lean

/-- JSON 回應（UTF-8，緊湊格式）。 -/
def Response.json (j : Json) (status : Nat := 200) : Response :=
  { status := status
    headers := #[("content-type", "application/json; charset=utf-8")]
    body := (Json.compress j).toUTF8 }

/-- 以 `ToJson` 型別回應 JSON，例如 `Response.jsonOf msg 201`。 -/
def Response.jsonOf [ToJson α] (a : α) (status : Nat := 200) : Response :=
  Response.json (toJson a) status

/-- 解析請求主體為 JSON。 -/
def Request.json? (r : Request) : Except String Json :=
  Json.parse r.bodyText

/-- 把請求主體解析為型別 `α`（`deriving FromJson` 的型別），失敗時回傳錯誤訊息。 -/
def Request.bodyAs (r : Request) (α : Type) [FromJson α] : Except String α := do
  let j ← r.json?
  fromJson? j

/-- 統一的錯誤格式：`{"error": {"code", "message", "request_id"}}`。 -/
def Response.error (requestId : String) (status : Nat) (code message : String) : Response :=
  Response.json (Json.mkObj [
    ("error", Json.mkObj [
      ("code", toJson code),
      ("message", toJson message),
      ("request_id", toJson requestId)])]) status

/-- 依狀態碼給錯誤代碼（snake_case）。 -/
def errorCodeOf : Nat → String
  | 400 => "bad_request"
  | 401 => "unauthorized"
  | 403 => "forbidden"
  | 404 => "not_found"
  | 405 => "method_not_allowed"
  | 409 => "conflict"
  | 413 => "payload_too_large"
  | 422 => "unprocessable"
  | 429 => "too_many_requests"
  | 431 => "headers_too_large"
  | 500 => "internal_error"
  | 501 => "not_implemented"
  | 503 => "service_unavailable"
  | 505 => "http_version_not_supported"
  | _ => "error"

private def errorSentinel : String := "\\x00leanweb-error\\x00"

/-- 拋出帶狀態碼的錯誤：`runHandler` 會把它轉成統一格式的 JSON 錯誤回應。
    用於 typed params、驗證失敗等「預期中」的錯誤。 -/
def throwHttpError (status : Nat) (code message : String) : IO α :=
  throw (IO.userError (errorSentinel ++ Json.compress (Json.mkObj [
    ("status", toJson status),
    ("code", toJson code),
    ("message", toJson message)])))

/-- 從例外的訊息解析 sentinel 錯誤；非 sentinel 錯誤回傳 none。 -/
def parseHttpError (msg : String) : Option (Nat × String × String) := Id.run do
  let cs := msg.toList
  let sentinel := errorSentinel.toList
  if cs.length < sentinel.length || (cs.take sentinel.length) != sentinel then
    return none
  let rest := String.join ((cs.drop sentinel.length).map Char.toString)
  match Json.parse rest with
  | .ok j => Id.run do
    match j.getObjValAs? Nat "status", j.getObjValAs? String "code", j.getObjValAs? String "message" with
    | .ok status, .ok code, .ok message => return some (status, code, message)
    | _, _, _ => return none
  | .error _ => return none

end LeanWeb
