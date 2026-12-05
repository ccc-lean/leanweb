namespace LeanWeb.Crypto

private def alphabet : Array Char :=
  "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".toList.toArray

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

end LeanWeb.Crypto
