import LeanWeb.Util

namespace LeanWeb

/-- 解析後的 URL（僅支援 http 與 https）。 -/
structure Url where
  scheme : String
  host : String
  port : UInt16
  /-- 路徑加查詢字串，至少為 "/"。 -/
  path : String
  deriving Repr, BEq, Inhabited

namespace Url

def defaultPort (scheme : String) : UInt16 :=
  if scheme == "https" then 443 else 80

/-- 不含連接埠（若為預設連接埠）的 URL 字串。 -/
def toString (u : Url) : String :=
  let portPart := if u.port == defaultPort u.scheme then "" else s!":{u.port}"
  s!"{u.scheme}://{u.host}{portPart}{u.path}"

/-- 去掉 `#fragment`。 -/
def stripFragment (s : String) : String :=
  match s.splitOn "#" with
  | [] => s
  | p :: _ => p

/-- 解析絕對 URL，例如 `http://example.com:8080/a?b=1`。 -/
def parse (raw : String) : Except String Url := do
  let s := stripFragment (trimStr raw)
  let (scheme, rest) ←
    match s.splitOn "://" with
    | [sc, r] => pure (sc.toLower, r)
    | _ => throw s!"not an absolute URL: {raw}"
  unless scheme == "http" || scheme == "https" do
    throw s!"unsupported scheme: {scheme}"
  let (authority, path) :=
    match rest.splitOn "/" with
    | [a] => (a, "/")
    | a :: parts => (a, "/" ++ "/".intercalate parts)
    | [] => (rest, "/")
  if authority.isEmpty then throw s!"missing host: {raw}"
  let (host, port) ←
    match authority.splitOn ":" with
    | [h] => pure (h.toLower, defaultPort scheme)
    | [h, p] =>
      match p.toNat? with
      | some n => if n < 65536 then pure (h.toLower, n.toUInt16) else throw s!"bad port: {p}"
      | none => throw s!"bad port: {p}"
    | _ => throw s!"bad authority: {authority}"
  return { scheme := scheme, host := host, port := port, path := path }

/-- 去掉路徑中的 `.` 與 `..` 段。 -/
def normalizePath (p : String) : String :=
  let (pathPart, query) :=
    match p.splitOn "?" with
    | [a] => (a, "")
    | a :: rest => (a, "?" ++ "?".intercalate rest)
    | [] => ("/", "")
  let segs := pathPart.splitOn "/"
  let out := segs.foldl (init := ([] : List String)) fun acc seg =>
    if seg == "" || seg == "." then acc
    else if seg == ".." then acc.tail
    else seg :: acc
  "/" ++ "/".intercalate out.reverse ++ query

/-- 依 base 解析連結（href）：支援絕對 URL、協定相對 `//host/x`、根相對 `/x` 與相對路徑。 -/
def resolve (base : Url) (ref : String) : Option Url :=
  let r := trimStr ref
  if r.isEmpty || r.startsWith "#" then none
  else if (r.splitOn "://").length > 1 then
    (parse r).toOption
  else if r.startsWith "//" then
    (parse (base.scheme ++ ":" ++ r)).toOption
  else
    let r' := stripFragment r
    let path :=
      if r'.startsWith "/" then normalizePath r'
      else
        let dir := match base.path.splitOn "?" with
          | p :: _ => (p.splitOn "/").dropLast
          | [] => []
        normalizePath ("/".intercalate dir ++ "/" ++ r')
    some { base with path := path }

end Url
end LeanWeb
