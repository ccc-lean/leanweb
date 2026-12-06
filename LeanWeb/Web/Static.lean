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

/-- 由檔案的中繼資料產生 ETag（修改時間加大小）。 -/
def fileEtag (m : IO.FS.Metadata) : String :=
  s!"\"{m.modified.sec}-{m.modified.nsec.toNat}-{m.byteSize.toNat}\""

/-- `If-None-Match` 是否命中（支援逗號分隔清單、`*` 與弱驗證器）。 -/
def etagMatches (ifNoneMatch etag : String) : Bool :=
  ifNoneMatch.splitOn "," |>.map trimStr |>.any fun t =>
    t == etag || t == "*" || t == "W/" ++ etag

/-- 單一 Range 的解析結果。 -/
inductive RangeSpec where
  /-- 不是可辨識的 `bytes=` 範圍（忽略，回完整內容）。 -/
  | ignore
  /-- 可滿足的範圍（含頭尾）。 -/
  | satisfy (start stop : Nat)
  /-- 無法滿足（回 416）。 -/
  | unsatisfiable

/-- 解析單一 `Range: bytes=` 標頭（多個範圍一律忽略）。 -/
def parseRange (header : String) (size : Nat) : RangeSpec :=
  let h := trimStr header
  if !h.toLower.startsWith "bytes=" then .ignore
  else
    let spec := trimStr (strOfChars (h.toList.drop 6))
    match spec.splitOn "," with
    | [part] =>
      match (trimStr part).splitOn "-" with
      | [startStr, endStr] =>
        if startStr.isEmpty then
          -- 後綴範圍：bytes=-N
          match endStr.toNat? with
          | none => .ignore
          | some 0 => .unsatisfiable
          | some n => if size == 0 then .unsatisfiable
                      else if n >= size then .satisfy 0 (size - 1)
                      else .satisfy (size - n) (size - 1)
        else
          let stop? := if endStr.isEmpty then some (if size == 0 then 0 else size - 1) else endStr.toNat?
          match startStr.toNat?, stop? with
          | some start, some stop =>
            if size == 0 || start >= size || start > stop then .unsatisfiable
            else .satisfy start (min stop (size - 1))
          | _, _ => .ignore
      | _ => .ignore
    | _ => .ignore

/-- 從根目錄提供檔案（支援 `If-None-Match` / 304 與單一 `Range` / 206）：
    不存在回 404，不安全的路徑回 403。 -/
def serveFileConditional (root : System.FilePath) (req : Request) (rel : String) : IO Response := do
  match safeRelPath? rel with
  | none => return Response.text "403 Forbidden" 403
  | some p =>
    let file := root / p
    if !(← file.pathExists) || (← file.isDir) then
      return Response.text "404 Not Found" 404
    let md ← file.metadata
    let size := md.byteSize.toNat
    let etag := fileEtag md
    let base : Array (String × String) :=
      #[("content-type", mimeType p), ("cache-control", "no-cache"),
        ("etag", etag), ("accept-ranges", "bytes")]
    let inm := (req.header? "if-none-match").getD ""
    if !inm.isEmpty && etagMatches inm etag then
      return { status := 304, headers := base }
    let full : IO Response := do
      let bytes ← IO.FS.readBinFile file
      return { status := 200, headers := base, body := bytes }
    match req.header? "range" with
    | none => full
    | some rh =>
      match parseRange rh size with
      | .ignore => full
      | .unsatisfiable =>
        return { status := 416, headers := base.push ("content-range", s!"bytes */{size}") }
      | .satisfy start stop =>
        let bytes ← IO.FS.readBinFile file
        return { status := 206
                 headers := base.push ("content-range", s!"bytes {start}-{stop}/{size}")
                 body := bytes.extract start (stop + 1) }

/-- 從根目錄提供檔案（不處理條件請求；保留給既有程式碼）。 -/
def serveFile (root : System.FilePath) (rel : String) : IO Response :=
  serveFileConditional root
    { method := "GET", path := "", query := "", version := "HTTP/1.1"
      headers := #[], body := ByteArray.empty } rel

/-- 註冊靜態檔案路由：`base/*path` 對應到磁碟上的 `root` 目錄。 -/
def App.static (app : App) (base root : String) : App :=
  app.get (base ++ "/*path") fun ctx =>
    serveFileConditional (System.FilePath.mk root) ctx.req ((ctx.param? "path").getD "")

end LeanWeb
