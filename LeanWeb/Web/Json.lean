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

end LeanWeb
