import LeanWeb.Client.Client

namespace LeanWeb.Client

/-- 反轉 HTML 屬性值中最常見的實體（僅處理 `&amp;`）。 -/
def unescapeAttr (s : String) : String := s.replace "&amp;" "&"

/-- 擷取 HTML 中所有 `href` 屬性值（大小寫不敏感，保留原始大小寫）。 -/
def extractHrefs (html : String) : Array String := Id.run do
  let cs := html.toList.toArray
  let lo := html.toLower.toList.toArray   -- toLower 不改變字元數，因此索引一致
  let pat := "href=".toList.toArray
  let mut out : Array String := #[]
  let mut i := 0
  while i + pat.size <= cs.size do
    if (List.range pat.size).all (fun j => lo[i + j]! == pat[j]!) then
      let mut k := i + pat.size
      if k < cs.size && (cs[k]! == '"' || cs[k]! == '\'') then
        let q := cs[k]!
        k := k + 1
        let start := k
        while k < cs.size && cs[k]! != q do
          k := k + 1
        out := out.push (strOfChars (cs.extract start k).toList)
        k := k + 1
      else
        let start := k
        while k < cs.size && !cs[k]!.isWhitespace && cs[k]! != '>' do
          k := k + 1
        out := out.push (strOfChars (cs.extract start k).toList)
      i := k
    else
      i := i + 1
  return (out.filter (!·.isEmpty)).map unescapeAttr

/-- 單一頁面的爬取結果。 -/
structure PageInfo where
  url : String
  status : Nat
  bytes : Nat
  links : Nat

/-- 廣度優先爬取。`sameHost` 為 true 時只追蹤與種子相同 host:port 的連結；每頁之間等待 `delayMs`。 -/
def crawl (seed : Url) (maxPages : Nat) (opts : Options) (sameHost : Bool := true)
    (delayMs : Nat := 0) (onPage : PageInfo → IO Unit := fun _ => pure ()) :
    IO (Array PageInfo) := do
  let mut queue : Array Url := #[seed]
  let mut seen : Array String := #[seed.toString]
  let mut qi := 0
  let mut pages : Array PageInfo := #[]
  while qi < queue.size && pages.size < maxPages do
    let u := queue[qi]!
    qi := qi + 1
    let res ←
      try
        pure (some (← fetch opts "GET" u ByteArray.empty 0))
      catch e =>
        IO.eprintln s!"[crawl] {u.toString}: {e}"
        pure none
    if let some r := res then
      let ct := ((r.response.header? "content-type").getD "").toLower
      let isHtml := decide ((ct.splitOn "html").length > 1)
      let links := if r.status == 200 && isHtml then extractHrefs r.text else #[]
      let info : PageInfo := { url := r.url.toString, status := r.status,
                               bytes := r.response.body.size, links := links.size }
      pages := pages.push info
      onPage info
      for href in links do
        if let some nu := Url.resolve r.url href then
          let sameOrigin := nu.host == seed.host && nu.port == seed.port && nu.scheme == seed.scheme
          let key := nu.toString
          if (!sameHost || sameOrigin) && !(seen.contains key) then
            seen := seen.push key
            queue := queue.push nu
    if delayMs > 0 then
      IO.sleep delayMs.toUInt32
  return pages

end LeanWeb.Client
