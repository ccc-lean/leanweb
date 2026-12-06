import LeanWeb.App
import LeanWeb.Web.Json

/-! 型別化的 path／query 參數：型別錯誤自動回 422（統一格式的 JSON 錯誤）。 -/

namespace LeanWeb
open Lean

/-- 從字串參數解析出型別 `α`。 -/
class FromParam (α : Type) where
  fromParam : String → Except String α

export FromParam (fromParam)

namespace FromParam

instance : FromParam String where
  fromParam s := .ok s

instance : FromParam Nat where
  fromParam s := match s.toNat? with
    | some n => .ok n
    | none => .error s!"'{s}' is not a non-negative integer"

instance : FromParam Int where
  fromParam s := match s.toInt? with
    | some n => .ok n
    | none => .error s!"'{s}' is not an integer"

instance : FromParam Bool where
  fromParam s :=
    match s.toLower with
    | "true" | "1" | "yes" => .ok true
    | "false" | "0" | "no" => .ok false
    | _ => .error s!"'{s}' is not a boolean"

instance [FromParam α] : FromParam (Option α) where
  fromParam s :=
    if s.isEmpty then .ok none
    else match fromParam (α := α) s with
      | .ok a => .ok (some a)
      | .error e => .error e

end FromParam

namespace Ctx

/-- 路徑參數，型別錯誤或缺少時拋出 422。 -/
def requireParam (α : Type) [FromParam α] (c : Ctx) (name : String) : IO α :=
  match c.param? name with
  | none => throwHttpError 422 "missing_param" s!"missing path parameter '{name}'"
  | some raw =>
    match fromParam (α := α) raw with
    | .ok a => return a
    | .error e => throwHttpError 422 "invalid_param" s!"invalid path parameter '{name}': {e}"

/-- 查詢參數，型別錯誤或缺少時拋出 422。 -/
def requireQuery (α : Type) [FromParam α] (c : Ctx) (name : String) : IO α :=
  match c.req.queryParam? name with
  | none => throwHttpError 422 "missing_query" s!"missing query parameter '{name}'"
  | some raw =>
    match fromParam (α := α) raw with
    | .ok a => return a
    | .error e => throwHttpError 422 "invalid_query" s!"invalid query parameter '{name}': {e}"

/-- 查詢參數，可有可無；提供但型別錯誤時拋出 422。 -/
def queryOpt (α : Type) [FromParam α] (c : Ctx) (name : String) : IO (Option α) :=
  match c.req.queryParam? name with
  | none => return none
  | some raw =>
    match fromParam (α := α) raw with
    | .ok a => return a
    | .error e => throwHttpError 422 "invalid_query" s!"invalid query parameter '{name}': {e}"

/-- 查詢參數；缺少時用預設值，型別錯誤時拋出 422。 -/
def queryOr (α : Type) [FromParam α] (c : Ctx) (name : String) (d : α) : IO α := do
  return (← queryOpt (α := α) c name).getD d

end Ctx

namespace Request

/-- 把請求主體解析為 `α`；格式錯誤時拋出 422（統一錯誤格式）。 -/
def requireBody (α : Type) [FromJson α] (r : Request) : IO α :=
  match r.bodyAs α with
  | .ok a => return a
  | .error e => throwHttpError 422 "invalid_body" s!"invalid request body: {e}"

end Request

end LeanWeb
