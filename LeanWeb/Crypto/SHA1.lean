namespace LeanWeb.Crypto

private def rotl32 (x n : UInt32) : UInt32 := (x <<< n) ||| (x >>> (32 - n))

/-- SHA-1（純 Lean 實作，FIPS 180-4）。WebSocket 握手需要它。 -/
def sha1 (msg : ByteArray) : ByteArray := Id.run do
  let ml : UInt64 := msg.size.toUInt64 * 8
  let mut data := msg.push 0x80
  let zeros := (56 + 64 - (msg.size + 1) % 64) % 64
  for _ in [0:zeros] do
    data := data.push 0
  for i in [0:8] do
    data := data.push (ml >>> (56 - 8 * i.toUInt64)).toUInt8
  let mut h : Array UInt32 := #[0x67452301, 0xEFCDAB89, 0x98BADCFE, 0x10325476, 0xC3D2E1F0]
  for bi in [0:data.size / 64] do
    let base := bi * 64
    let mut w : Array UInt32 := (Array.range 80).map fun _ => 0
    for i in [0:16] do
      let j := base + 4 * i
      w := w.set! i ((data[j]!.toUInt32 <<< 24) ||| (data[j + 1]!.toUInt32 <<< 16)
        ||| (data[j + 2]!.toUInt32 <<< 8) ||| data[j + 3]!.toUInt32)
    for i in [16:80] do
      w := w.set! i (rotl32 (w[i - 3]! ^^^ w[i - 8]! ^^^ w[i - 14]! ^^^ w[i - 16]!) 1)
    let mut a := h[0]!
    let mut b := h[1]!
    let mut c := h[2]!
    let mut d := h[3]!
    let mut e := h[4]!
    for i in [0:80] do
      let f : UInt32 :=
        if i < 20 then (b &&& c) ||| ((~~~b) &&& d)
        else if i < 40 then b ^^^ c ^^^ d
        else if i < 60 then (b &&& c) ||| (b &&& d) ||| (c &&& d)
        else b ^^^ c ^^^ d
      let k : UInt32 :=
        if i < 20 then 0x5A827999
        else if i < 40 then 0x6ED9EBA1
        else if i < 60 then 0x8F1BBCDC
        else 0xCA62C1D6
      let t := rotl32 a 5 + f + e + k + w[i]!
      e := d
      d := c
      c := rotl32 b 30
      b := a
      a := t
    h := h.set! 0 (h[0]! + a)
    h := h.set! 1 (h[1]! + b)
    h := h.set! 2 (h[2]! + c)
    h := h.set! 3 (h[3]! + d)
    h := h.set! 4 (h[4]! + e)
  let mut out := ByteArray.empty
  for x in h do
    out := out.push (x >>> 24).toUInt8
    out := out.push (x >>> 16).toUInt8
    out := out.push (x >>> 8).toUInt8
    out := out.push x.toUInt8
  return out

end LeanWeb.Crypto
