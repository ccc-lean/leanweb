namespace LeanWeb


/-- 由字元列表組成字串（不使用已棄用的 `String.mk`）。 -/
def strOfChars (cs : List Char) : String := String.join (cs.map Char.toString)

/-- 去除首尾空白。 -/
def trimStr (s : String) : String :=
  strOfChars ((s.toList.dropWhile Char.isWhitespace).reverse.dropWhile Char.isWhitespace |>.reverse)

/-- 在位元組序列中尋找子序列，回傳起始位置。 -/
def findSeq (b pat : ByteArray) : Option Nat := Id.run do
  if pat.size == 0 || b.size < pat.size then return none
  for i in [0:b.size - pat.size + 1] do
    let mut ok := true
    for j in [0:pat.size] do
      if b[i + j]! != pat[j]! then
        ok := false
        break
    if ok then return some i
  return none

private def hexVal (b : UInt8) : Option UInt8 :=
  if b >= 48 && b <= 57 then some (b - 48)
  else if b >= 65 && b <= 70 then some (b - 55)
  else if b >= 97 && b <= 102 then some (b - 87)
  else none

/-- 解析十六進位字串（不含 `0x` 前綴）；空字串或含非法字元時回傳 none。 -/
def hexNat? (s : String) : Option Nat :=
  if s.isEmpty then none
  else s.toList.foldl (fun acc c =>
    acc.bind fun n =>
      if c.isDigit then some (n * 16 + (c.toNat - '0'.toNat))
      else if 'a' ≤ c && c ≤ 'f' then some (n * 16 + (c.toNat - 'a'.toNat + 10))
      else if 'A' ≤ c && c ≤ 'F' then some (n * 16 + (c.toNat - 'A'.toNat + 10))
      else none) (some 0)

/-- 把自然數轉為小寫十六進位字串。 -/
def natToHex (n : Nat) : String :=
  String.join ((Nat.toDigits 16 n).map Char.toString)

/-- URL 解碼：`+` 轉為空白，`%XX` 轉為對應位元組；無效的 UTF-8 時保留原字串。 -/
def urlDecode (s : String) : String := Id.run do
  let bs := s.toUTF8
  let mut out := ByteArray.empty
  let mut i := 0
  while i < bs.size do
    let c := bs[i]!
    if c == 43 then
      out := out.push 32
      i := i + 1
    else if c == 37 && i + 2 < bs.size then
      match hexVal bs[i + 1]!, hexVal bs[i + 2]! with
      | some h, some l =>
        out := out.push (h * 16 + l)
        i := i + 3
      | _, _ =>
        out := out.push c
        i := i + 1
    else
      out := out.push c
      i := i + 1
  return (String.fromUTF8? out).getD s

/-- 產生 16 個隨機位元組的十六進位 request id。 -/
def newRequestId : IO String := do
  let bytes ← IO.getRandomBytes 16
  return String.join (bytes.toList.map fun b =>
    let n := b.toNat
    natToHex (n / 16) ++ natToHex (n % 16))
end LeanWeb
