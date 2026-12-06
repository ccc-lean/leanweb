import LeanWeb.Crypto.SHA1
import LeanWeb.Crypto.SHA256
import LeanWeb.Crypto.Base64

open LeanWeb.Crypto

def hex (bs : ByteArray) : String :=
  String.join (bs.toList.map fun b =>
    let s := (Nat.toDigits 16 b.toNat)
    if s.length == 1 then "0" ++ String.join (s.map Char.toString) else String.join (s.map Char.toString))

def main : IO Unit := do
  -- 向量來自 FIPS 180-4 與 Python hashlib
  IO.println s!"sha1(abc)={hex (sha1 "abc".toUTF8)}"
  IO.println s!"sha1(empty)={hex (sha1 ByteArray.empty)}"
  IO.println s!"sha1(long)={hex (sha1 ("a".pushn 'b' 200).toUTF8)}"
  let key := "dGhlIHNhbXBsZSBub25jZQ=="
  IO.println s!"ws_accept={base64Encode (sha1 (key ++ "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").toUTF8)}"
  IO.println s!"b64(f)={base64Encode "f".toUTF8}"
  IO.println s!"b64(fo)={base64Encode "fo".toUTF8}"
  IO.println s!"b64(foobar)={base64Encode "foobar".toUTF8}"

  -- SHA-256 / HMAC-SHA256 的自我檢查：不符時以非零結束，讓 run_all.sh 抓到
  let expect (name actual expected : String) : IO Bool := do
    if actual == expected then
      IO.println s!"PASS {name}"
      return true
    IO.println s!"FAIL {name}: got {actual}, want {expected}"
    return false
  let mut ok := true
  ok := (← expect "sha256(abc)" (hex (sha256 "abc".toUTF8)) "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad") && ok
  ok := (← expect "sha256(empty)" (hex (sha256 ByteArray.empty)) "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855") && ok
  ok := (← expect "sha256(448-bit)" (hex (sha256 "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".toUTF8))
    "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1") && ok
  ok := (← expect "hmac-sha256(rfc)" (hex (hmacSha256 "key".toUTF8 "The quick brown fox jumps over the lazy dog".toUTF8))
    "f7bc83f430538424b13298e6aa6fb143ef4d59a14946175997479dbc2d1a3cd8") && ok
  ok := (← expect "hmac-sha256(long-key)" (hex (hmacSha256 ("a".pushn 'a' 130).toUTF8 "test message".toUTF8))
    "0e1d5769ea0d221ba300e6422f3a3409e3f08919c8e68d5caec330140a57a620") && ok
  let all := Id.run do
    let mut bs := ByteArray.empty
    for i in [0:256] do
      bs := bs.push i.toUInt8
    return bs
  ok := (← expect "b64url-roundtrip"
    (hex ((base64UrlDecode (base64UrlEncode all)).getD ByteArray.empty)) (hex all)) && ok
  if !ok then
    IO.Process.exit 1
