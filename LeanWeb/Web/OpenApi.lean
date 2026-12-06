import LeanWeb.App
import Lean.Data.Json

/-! 從路由表產生 OpenAPI 3.0 文件，附 Swagger UI 頁面。
    路徑參數（`:id`、`*path`）自動轉成 path parameter；
    其餘的摘要、查詢參數、request body 與回應結構由 `RouteDoc` 提供。 -/

namespace LeanWeb
open Lean

/-- 一個非路徑參數的描述（path 參數會從路由模式自動產生）。 -/
structure Parameter where
  name : String
  location : String := "query"
  required : Bool := false
  schema : Json := toJson "string"
  description : Option String := none

/-- 一個回應的描述。 -/
structure ResponseDoc where
  description : String
  schema : Option Json := none
  contentType : String := "application/json"

/-- 一個 HTTP 操作的描述。 -/
structure OperationDoc where
  summary : Option String := none
  tags : Array String := #[]
  parameters : Array Parameter := #[]
  /-- (content-type, schema) -/
  requestBody : Option (String × Json) := none
  responses : Array (Nat × ResponseDoc) := #[]

/-- 一條路由的文件：以 method 與 pattern 對應到路由表。 -/
structure RouteDoc where
  method : String
  pattern : String
  op : OperationDoc := {}

/-- OpenAPI 文件的 `info` 區段。 -/
structure OpenApiInfo where
  title : String
  version : String
  description : Option String := none

private def isParamSeg (seg : String) : Bool := seg.startsWith ":" || seg.startsWith "*"

private def paramName (seg : String) : String := strOfChars (seg.toList.drop 1)

/-- 路由模式轉成 OpenAPI 的路徑（`:id` → `{id}`）。 -/
def pathKeyOf (pattern : String) : String :=
  let segs := (parsePattern pattern).map fun seg =>
    if isParamSeg seg then "{" ++ paramName seg ++ "}" else seg
  "/" ++ "/".intercalate segs

private def pathKeyOfSegs : List String → String :=
  fun segs => pathKeyOf ("/" ++ "/".intercalate segs)

private def parameterJson (p : Parameter) : Json :=
  let base : List (String × Json) :=
    [("name", toJson p.name), ("in", toJson p.location), ("required", toJson p.required),
      ("schema", p.schema)]
  let withDesc := match p.description with
    | some d => base ++ [("description", toJson d)]
    | none => base
  Json.mkObj withDesc

private def operationJson (pat : List String) (doc : OperationDoc) : Json := Id.run do
  let mut params : Array Json := #[]
  for seg in pat do
    if isParamSeg seg then
      params := params.push (Json.mkObj [
        ("name", toJson (paramName seg)),
        ("in", toJson "path"),
        ("required", toJson true),
        ("schema", toJson "string")])
  for p in doc.parameters do
    params := params.push (parameterJson p)
  let responses : List (String × Json) :=
    (if doc.responses.isEmpty then #[(200, { description := "OK" })] else doc.responses)
    |>.toList
    |>.map fun (status, rd) =>
      let content := match rd.schema with
        | some schema => Json.mkObj [(rd.contentType, Json.mkObj [("schema", schema)])]
        | none => Json.mkObj []
      (toString status, Json.mkObj [("description", toJson rd.description), ("content", content)])
  let mut op := Json.mkObj ([
    ("responses", Json.mkObj responses)] ++
    (match doc.summary with
      | some s => [("summary", toJson s)]
      | none => []) ++
    (if doc.tags.isEmpty then [] else [("tags", toJson doc.tags)]) ++
    (if params.isEmpty then [] else [("parameters", toJson params)]))
  if let some (ct, schema) := doc.requestBody then
    op := Json.setObjVal! op "requestBody" (Json.mkObj [
      ("required", toJson true),
      ("content", Json.mkObj [(ct, Json.mkObj [("schema", schema)])])])
  return op

/-- 產生 OpenAPI 3.0 的 JSON（只有 HTTP 路由；WebSocket 不在 OpenAPI 範圍內）。 -/
def openApiJson (info : OpenApiInfo) (app : App) (docs : Array RouteDoc := #[])
    (servers : Array String := #[]) : Json := Id.run do
  let mut paths : List (String × Json) := []
  for r in app.routes do
    if let .http m pat _ _ := r then
      let key := pathKeyOfSegs pat
      let doc := docs.find? fun d =>
        d.method.toLower == m.toLower && pathKeyOf d.pattern == key
      let op := operationJson pat (match doc with | some d => d.op | none => {})
      let item := (m.toLower, op)
      let merged : List (String × Json) :=
        match paths.find? (fun p => p.1 == key) with
        | some (_, ops) =>
          let opsJson := match ops with
            | .obj pairs => pairs.toList ++ [item]
            | _ => [item]
          (key, Json.mkObj opsJson) :: (paths.filter (fun p => p.1 != key))
        | none => (key, Json.mkObj [item]) :: paths
      paths := merged
  let infoJson : List (String × Json) :=
    [("title", toJson info.title), ("version", toJson info.version)] ++
    (match info.description with
      | some d => [("description", toJson d)]
      | none => [])
  return Json.mkObj [
    ("openapi", toJson "3.0.3"),
    ("info", Json.mkObj infoJson),
    ("servers", toJson servers),
    ("paths", Json.mkObj paths)]

/-- Swagger UI 頁面（載入 CDN 上的 swagger-ui；離線環境會顯示空白頁）。 -/
def OpenApi.ui (specPath : String := "/openapi.json") : Response :=
  let js := "window.onload = () => SwaggerUIBundle({ url: '" ++ specPath ++ "', dom_id: '#swagger-ui' });"
  Response.html ("<!doctype html><html><head><meta charset=\"utf-8\">\n" ++
    "<title>API docs</title>\n" ++
    "<link rel=\"stylesheet\" href=\"https://unpkg.com/swagger-ui-dist@5/swagger-ui.css\"></head>\n" ++
    "<body><div id=\"swagger-ui\"></div>\n" ++
    "<script src=\"https://unpkg.com/swagger-ui-dist@5/swagger-ui-bundle.js\"></script>\n" ++
    "<script>" ++ js ++ "</script></body></html>")

end LeanWeb
