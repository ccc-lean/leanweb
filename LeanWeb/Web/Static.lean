import LeanWeb.App

namespace LeanWeb

/-- 依副檔名決定 Content-Type。 -/
def mimeType (path : String) : String :=
  let ext := ((path.splitOn ".").getLast?.getD "").toLower
  match ext with
  | "html" | "htm" => "text/html; charset=utf-8"
  | "css" => "text/css; charset=utf-8"
  | "js" | "mjs" => "text/javascript; charset=utf-8"
  | "json" => "application/json; charset=utf-8"
  | "txt" => "text/plain; charset=utf-8"
  | "svg" => "image/svg+xml"
  | "png" => "image/png"
  | "jpg" | "jpeg" => "image/jpeg"
  | "gif" => "image/gif"
  | "webp" => "image/webp"
  | "ico" => "image/x-icon"
  | "woff2" => "font/woff2"
  | "wasm" => "application/wasm"
  | _ => "application/octet-stream"

/-- 把已解碼的相對路徑轉為安全的檔案路徑。拒絕 `..`、反斜線與 NUL；
    空路徑與結尾的 `/` 對應 `index.html`。 -/
def safeRelPath? (rel : String) : Option String :=
  if rel.contains '\\' || rel.contains (Char.ofNat 0) then none
  else
    let segs := (rel.splitOn "/").filter fun s => !s.isEmpty && s != "."
    if segs.any (· == "..") then none
    else
      let p := "/".intercalate segs
      if p.isEmpty then some "index.html"
      else if rel.endsWith "/" then some (p ++ "/index.html")
      else some p

/-- 從根目錄提供檔案：不存在回 404，不安全的路徑回 403。 -/
def serveFile (root : System.FilePath) (rel : String) : IO Response := do
  match safeRelPath? rel with
  | none => return Response.text "403 Forbidden" 403
  | some p =>
    let file := root / p
    if !(← file.pathExists) || (← file.isDir) then
      return Response.text "404 Not Found" 404
    let bytes ← IO.FS.readBinFile file
    return (Response.bytes bytes (mimeType p)).withHeader "cache-control" "no-cache"

/-- 註冊靜態檔案路由：`base/*path` 對應到磁碟上的 `root` 目錄。 -/
def App.static (app : App) (base root : String) : App :=
  app.get (base ++ "/*path") fun ctx =>
    serveFile (System.FilePath.mk root) ((ctx.param? "path").getD "")

end LeanWeb
