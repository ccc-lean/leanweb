import LeanWeb.Web.Http

namespace LeanWeb

/-- 在 ByteArray 中以 `\r\n` 切行：回傳 (該行, 剩餘)。 -/
private def splitLine (b : ByteArray) : Option (ByteArray × ByteArray) :=
  (findSeq b "\r\n".toUTF8).map fun i => (b.extract 0 i, b.extract (i + 2) b.size)

/-- Nat.fromDigits? 不一定存在於所有版本，這裡提供自己的版本。 -/
private def hexDigits? (s : String) : Option Nat :=
  if s.isEmpty then none
  else s.toList.foldl (fun acc c => acc.bind fun n =>
    if c.isDigit then some (n * 16 + (c.toNat - '0'.toNat))
    else if 'a' ≤ c && c ≤ 'f' then some (n * 16 + (c.toNat - 'a'.toNat + 10))
    else if 'A' ≤ c && c ≤ 'F' then some (n * 16 + (c.toNat - 'A'.toNat + 10))
    else none) (some 0)

/-- 解析 chunked 傳輸編碼的主體（RFC 9112 §7.1）。 -/
partial def decodeChunked (b : ByteArray) : Except String ByteArray :=
  go b ByteArray.empty
where
  go (rest acc : ByteArray) : Except String ByteArray :=
    match splitLine rest with
    | none => .error "chunked: missing chunk size line"
    | some (sizeLine, after) =>
      let hexPart := (String.fromUTF8! sizeLine).splitOn ";" |>.head!
      match hexDigits? (trimStr hexPart) with
      | none => .error s!"chunked: bad chunk size '{trimStr hexPart}'"
      | some 0 =>
        -- 結尾的 trailer 區段：直到空行
        .ok acc
      | some n =>
        if after.size < n + 2 then .error "chunked: truncated chunk"
        else
          go (after.extract (n + 2) after.size) (acc ++ after.extract 0 n)

/-- 解析狀態行與標頭區段（不含結尾的空行）。 -/
def parseHead (head : String) : Except String (Nat × Array (String × String)) := do
  let lines := head.splitOn "\r\n"
  let status ←
    match lines with
    | statusLine :: _ =>
      match (statusLine.splitOn " ").filter (!·.isEmpty) with
      | v :: code :: _ =>
        if !(v.startsWith "HTTP/") then throw s!"bad status line: {statusLine}"
        match code.toNat? with
        | some c => pure c
        | none => throw s!"bad status code: {code}"
      | _ => throw s!"bad status line: {statusLine}"
    | [] => throw "empty response"
  let headers := (lines.drop 1).foldl (init := #[]) fun acc l =>
    match l.splitOn ":" with
    | k :: vs => if k.isEmpty then acc else acc.push (trimStr k |>.toLower, trimStr (":".intercalate vs))
    | [] => acc
  return (status, headers)

/-- 解析完整的 HTTP/1.x 回應（連線已讀到結束）。 -/
def parseResponse (raw : ByteArray) : Except String Response := do
  let some i := findSeq raw "\r\n\r\n".toUTF8
    | throw "no header terminator in response"
  let (status, headers) ← parseHead (String.fromUTF8! (raw.extract 0 i))
  let body := raw.extract (i + 4) raw.size
  let findH (n : String) : Option String := (headers.find? (·.1 == n)).map (·.2)
  let te := ((findH "transfer-encoding").getD "").toLower
  let isChunked := decide ((te.splitOn "chunked").length > 1)
  let bodyBytes ←
    if isChunked then decodeChunked body
    else
      match findH "content-length" >>= String.toNat? with
      | some n =>
        if body.size < n then throw "truncated body"
        pure (body.extract 0 n)
      | none => pure body
  return { status := status, headers := headers, body := bodyBytes }

/-- 序列化 HTTP/1.1 請求（Connection: close）。 -/
def serializeRequest (method host path : String) (headers : Array (String × String))
    (body : ByteArray) : ByteArray :=
  let needsLength := body.size > 0 || method == "POST" || method == "PUT"
  let head := s!"{method} {path} HTTP/1.1\r\nhost: {host}\r\nconnection: close\r\n" ++
    String.join (headers.toList.map fun (k, v) => s!"{k}: {v}\r\n") ++
    (if needsLength then s!"content-length: {body.size}\r\n" else "") ++
    "\r\n"
  head.toUTF8 ++ body

end LeanWeb
