import LeanWeb.Web.Http
import Lean.Data.Json

namespace LeanWeb
open Lean

/-- JSON 回應（UTF-8，緊湊格式）。 -/
def Response.json (j : Json) (status : Nat := 200) : Response :=
  { status := status
    headers := #[("content-type", "application/json; charset=utf-8")]
    body := (Json.compress j).toUTF8 }

/-- 解析請求主體為 JSON。 -/
def Request.json? (r : Request) : Except String Json :=
  Json.parse r.bodyText

end LeanWeb
