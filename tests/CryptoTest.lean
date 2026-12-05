import LeanWeb.Crypto.SHA1
import LeanWeb.Crypto.Base64

open LeanWeb.Crypto

def hex (bs : ByteArray) : String :=
  String.join (bs.toList.map fun b =>
    let s := (Nat.toDigits 16 b.toNat)
    if s.length == 1 then "0" ++ String.join (s.map Char.toString) else String.join (s.map Char.toString))

def main : IO Unit := do
  -- 向量來自 FIPS 180-4 與 Python hashlib（tests/reference_crypto.py 會重新計算比對）
  IO.println s!"sha1(abc)={hex (sha1 "abc".toUTF8)}"
  IO.println s!"sha1(empty)={hex (sha1 ByteArray.empty)}"
  IO.println s!"sha1(long)={hex (sha1 ("a".pushn 'b' 200).toUTF8)}"
  let key := "dGhlIHNhbXBsZSBub25jZQ=="
  IO.println s!"ws_accept={base64Encode (sha1 (key ++ "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").toUTF8)}"
  IO.println s!"b64(f)={base64Encode "f".toUTF8}"
  IO.println s!"b64(fo)={base64Encode "fo".toUTF8}"
  IO.println s!"b64(foobar)={base64Encode "foobar".toUTF8}"
