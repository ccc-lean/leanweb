import LeanWeb.Crypto.SHA1

namespace LeanWeb.Crypto

private def rotl32 (x n : UInt32) : UInt32 := (x <<< n) ||| (x >>> (32 - n))

private def rotr32 (x n : UInt32) : UInt32 := (x >>> n) ||| (x <<< (32 - n))

private def k : Array UInt32 :=
  #[0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
    0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
    0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
    0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
    0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
    0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
    0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
    0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2]

/-- SHA-256（純 Lean 實作，FIPS 180-4）。簽章 cookie 的 HMAC 需要。 -/
def sha256 (msg : ByteArray) : ByteArray := Id.run do
  let ml : UInt64 := msg.size.toUInt64 * 8
  let mut data := msg.push 0x80
  let zeros := (56 + 64 - (msg.size + 1) % 64) % 64
  for _ in [0:zeros] do
    data := data.push 0
  for i in [0:8] do
    data := data.push (ml >>> (56 - 8 * i.toUInt64)).toUInt8
  let mut h : Array UInt32 :=
    #[0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
      0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19]
  for bi in [0:data.size / 64] do
    let base := bi * 64
    let mut w : Array UInt32 := (Array.range 64).map fun _ => 0
    for i in [0:16] do
      let j := base + 4 * i
      w := w.set! i ((data[j]!.toUInt32 <<< 24) ||| (data[j + 1]!.toUInt32 <<< 16)
        ||| (data[j + 2]!.toUInt32 <<< 8) ||| data[j + 3]!.toUInt32)
    for i in [16:64] do
      let s0 := rotr32 w[i - 15]! 7 ^^^ rotr32 w[i - 15]! 18 ^^^ (w[i - 15]! >>> 3)
      let s1 := rotr32 w[i - 2]! 17 ^^^ rotr32 w[i - 2]! 19 ^^^ (w[i - 2]! >>> 10)
      w := w.set! i (w[i - 16]! + s0 + w[i - 7]! + s1)
    let mut a := h[0]!
    let mut b := h[1]!
    let mut c := h[2]!
    let mut d := h[3]!
    let mut e := h[4]!
    let mut f := h[5]!
    let mut g := h[6]!
    let mut hh := h[7]!
    for i in [0:64] do
      let s1 := rotr32 e 6 ^^^ rotr32 e 11 ^^^ rotr32 e 25
      let ch := (e &&& f) ||| ((~~~e) &&& g)
      let t1 := hh + s1 + ch + k[i]! + w[i]!
      let s0 := rotr32 a 2 ^^^ rotr32 a 13 ^^^ rotr32 a 22
      let maj := (a &&& b) ||| (a &&& c) ||| (b &&& c)
      let t2 := s0 + maj
      hh := g
      g := f
      f := e
      e := d + t1
      d := c
      c := b
      b := a
      a := t1 + t2
    h := #[h[0]! + a, h[1]! + b, h[2]! + c, h[3]! + d, h[4]! + e, h[5]! + f, h[6]! + g, h[7]! + hh]
  let mut out : ByteArray := ByteArray.empty
  for x in h do
    out := out.push (x >>> 24).toUInt8
    out := out.push (x >>> 16).toUInt8
    out := out.push (x >>> 8).toUInt8
    out := out.push x.toUInt8
  return out

/-- HMAC-SHA256（RFC 2104）。 -/
def hmacSha256 (key msg : ByteArray) : ByteArray := Id.run do
  let blockSize := 64
  let raw := if key.size > blockSize then sha256 key else key
  let k := Id.run do
    let mut k := raw
    for _ in [0:blockSize - raw.size] do
      k := k.push 0
    return k
  let mut ipad : ByteArray := ByteArray.empty
  let mut opad : ByteArray := ByteArray.empty
  for i in [0:blockSize] do
    let b := k[i]!
    ipad := ipad.push (b ^^^ 0x36)
    opad := opad.push (b ^^^ 0x5c)
  return sha256 (opad ++ sha256 (ipad ++ msg))

end LeanWeb.Crypto
