import LeanWeb

open LeanWeb LeanWeb.Client

/-- 用法：crawl <起始網址> [最多頁數=20] [每頁延遲 ms=0] [是否限同主機 1/0=1] -/
def main (args : List String) : IO Unit := do
  let seed := args.headD "http://127.0.0.1:8080/page/1"
  let maxPages := ((args.getD 1 "20").toNat?).getD 20
  let delay := ((args.getD 2 "0").toNat?).getD 0
  let sameHost := (args.getD 3 "1") != "0"
  match Url.parse seed with
  | .error e => IO.eprintln e
  | .ok u =>
    let pages ← crawl u maxPages {} sameHost delay
      (fun p => IO.println s!"{p.status} {p.bytes}B links={p.links}  {p.url}")
    IO.println s!"done: {pages.size} pages"
