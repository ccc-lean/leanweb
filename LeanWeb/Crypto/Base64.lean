namespace LeanWeb.Crypto

private def alphabet : Array Char :=
  "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".toList.toArray

private def urlAlphabet : Array Char :=
  "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_".toList.toArray

private def indexOf (alphabet : Array Char) (c : Char) : Option Nat :=
  alphabet.findIdx? (· == c)

private def decodeWith (alphabet : Array Char) (s : String) : Option ByteArray := Id.run do
  let mut acc : Nat := 0
  let mut bits := 0
  let mut out : ByteArray := ByteArray.empty
  for c in s.toList do
    if c == '=' then break
    match indexOf alphabet c with
    | none => return none
    | some v =>
      acc := acc * 64 + v
      bits := bits + 6
      if bits >= 8 then
        bits := bits - 8
        out := out.push ((acc >>> bits).toUInt8)
        acc := acc % (2 ^ bits)
  return some out

/-- Base64 編碼（標準字母表，含 `=` 補齊）。 -/
def base64Encode (bs : ByteArray) : String := Id.run do
  let n := bs.size
  let full := n / 3
  let mut out : Array Char := #[]
  for k in [0:full] do
    let b0 := bs[3 * k]!
    let b1 := bs[3 * k + 1]!
    let b2 := bs[3 * k + 2]!
    out := out.push alphabet[(b0 >>> 2).toNat]!
    out := out.push alphabet[((b0 &&& 3) <<< 4 ||| (b1 >>> 4)).toNat]!
    out := out.push alphabet[((b1 &&& 15) <<< 2 ||| (b2 >>> 6)).toNat]!
    out := out.push alphabet[(b2 &&& 63).toNat]!
  let rem := n % 3
  if rem == 1 then
    let b0 := bs[3 * full]!
    out := out.push alphabet[(b0 >>> 2).toNat]!
    out := out.push alphabet[((b0 &&& 3) <<< 4).toNat]!
    out := out.push '='
    out := out.push '='
  else if rem == 2 then
    let b0 := bs[3 * full]!
    let b1 := bs[3 * full + 1]!
    out := out.push alphabet[(b0 >>> 2).toNat]!
    out := out.push alphabet[((b0 &&& 3) <<< 4 ||| (b1 >>> 4)).toNat]!
    out := out.push alphabet[((b1 &&& 15) <<< 2).toNat]!
    out := out.push '='
  return String.join (out.toList.map Char.toString)

/-- Base64url 編碼（RFC 4648 §5，`-`/`_`，無補齊）；cookie 值使用。 -/
def base64UrlEncode (bs : ByteArray) : String := Id.run do
  let n := bs.size
  let full := n / 3
  let mut out : Array Char := #[]
  for k in [0:full] do
    let b0 := bs[3 * k]!
    let b1 := bs[3 * k + 1]!
    let b2 := bs[3 * k + 2]!
    out := out.push urlAlphabet[(b0 >>> 2).toNat]!
    out := out.push urlAlphabet[((b0 &&& 3) <<< 4 ||| (b1 >>> 4)).toNat]!
    out := out.push urlAlphabet[((b1 &&& 15) <<< 2 ||| (b2 >>> 6)).toNat]!
    out := out.push urlAlphabet[(b2 &&& 63).toNat]!
  let rem := n % 3
  if rem == 1 then
    let b0 := bs[3 * full]!
    out := out.push urlAlphabet[(b0 >>> 2).toNat]!
    out := out.push urlAlphabet[((b0 &&& 3) <<< 4).toNat]!
  else if rem == 2 then
    let b0 := bs[3 * full]!
    let b1 := bs[3 * full + 1]!
    out := out.push urlAlphabet[(b0 >>> 2).toNat]!
    out := out.push urlAlphabet[((b0 &&& 3) <<< 4 ||| (b1 >>> 4)).toNat]!
    out := out.push urlAlphabet[((b1 &&& 15) <<< 2).toNat]!
  return String.join (out.toList.map Char.toString)

/-- Base64url 解碼（接受標準字母表與補齊，容錯）。 -/
def base64UrlDecode (s : String) : Option ByteArray :=
  match decodeWith urlAlphabet s with
  | some bs => some bs
  | none => decodeWith alphabet s

end LeanWeb.Crypto
