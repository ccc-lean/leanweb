import LeanWeb.App
import LeanWeb.Web.Json
import Std.Sync
import Std.Data.HashMap

/-! 安全與限流：per-IP token bucket 限流（429）、安全標頭預設值、可信代理判斷。 -/

namespace LeanWeb
open Std.Net

/-! ## 可信代理 -/

/-- 環境變數 `LEANWEB_TRUSTED_PROXIES`（逗號分隔的 IP）解析。 -/
def parseTrustedProxies? (s : String) : Option (Array String) :=
  let parts := s.splitOn "," |>.map trimStr |>.filter (!·.isEmpty)
  if trimStr s |>.isEmpty then some #[]
  else if parts.all fun p => IPv4Addr.ofString p |>.isSome then some parts.toArray
  else none

/-! ## 安全標頭 -/

/-- 安全標頭設定；都是選用的，`nosniff` 建議恆開。 -/
structure SecurityHeadersConfig where
  /-- `X-Content-Type-Options: nosniff`。 -/
  nosniff : Bool := true
  /-- 設定時輸出 `Strict-Transport-Security: max-age=...`（瀏覽器在 HTTP 回應上會忽略）。 -/
  hstsMaxAgeSec : Option Nat := none
  /-- 設定時輸出 `Content-Security-Policy`。 -/
  contentSecurityPolicy : Option String := none
  /-- 設定時輸出 `X-Frame-Options`（例如 `DENY`）。 -/
  frameOptions : Option String := none

/-- 安全標頭中介層：在所有回應（含錯誤）加上設定的標頭。 -/
def securityHeaders (cfg : SecurityHeadersConfig) : Middleware := fun next ctx => do
  let resp ← next ctx
  let mut resp := resp
  if cfg.nosniff then
    resp := resp.setHeader "x-content-type-options" "nosniff"
  if let some age := cfg.hstsMaxAgeSec then
    resp := resp.setHeader "strict-transport-security" s!"max-age={age}"
  if let some csp := cfg.contentSecurityPolicy then
    resp := resp.setHeader "content-security-policy" csp
  if let some fo := cfg.frameOptions then
    resp := resp.setHeader "x-frame-options" fo
  return resp

/-! ## 限流（per-IP token bucket） -/

/-- 限流設定：桶容量（突發上限）與每秒回填的 token 數。 -/
structure RateLimitConfig where
  capacity : Nat := 60
  refillPerSec : Nat := 1
  /-- 計算用戶端 IP 時信任的代理（見 `Request.clientIp`）。 -/
  trustedProxies : Array String := #[]

private structure Bucket where
  tokens : Float
  lastMs : Nat

/-- Token bucket 限流器。以 `Request.clientIp` 為鍵；超過容量回 429 並附 `Retry-After`。 -/
structure RateLimiter where
  cfg : RateLimitConfig
  state : Std.Mutex (Std.HashMap String Bucket)

namespace RateLimiter

def new (cfg : RateLimitConfig := {}) : IO RateLimiter :=
  return { cfg := cfg, state := ← Std.Mutex.new (Std.HashMap.emptyWithCapacity) }

/-- 判定一次請求：none 表示允許，some 秒數表示建議的 `Retry-After`（秒）。 -/
def take (rl : RateLimiter) (key : String) : IO (Option Nat) := do
  let nowMs ← IO.monoMsNow
  rl.state.atomically do
    let map ← get
    let cap := rl.cfg.capacity.toFloat
    let b : Bucket := match map.get? key with
      | some b => b
      | none => { tokens := cap, lastMs := nowMs }
    let elapsedSec := (nowMs - b.lastMs) / 1000
    let tokens := min cap (b.tokens + (elapsedSec.toFloat * rl.cfg.refillPerSec.toFloat))
    if tokens >= 1.0 then
      set (map.insert key { tokens := tokens - 1.0, lastMs := nowMs })
      return none
    set (map.insert key { tokens := tokens, lastMs := nowMs })
    -- 需要多久才會有一個 token
    let needMs := ((1.0 - tokens) / rl.cfg.refillPerSec.toFloat * 1000.0).toUInt64.toNat
    -- 回傳秒數（無條件進位），供 `Retry-After` 使用
    return some (max 1 ((needMs + 999) / 1000))

/-- 限流中介層：以用戶端 IP 計算；被限流時回統一格式 429 並附 `Retry-After`。 -/
def middleware (rl : RateLimiter) : Middleware := fun next ctx => do
  match ← rl.take (ctx.req.clientIp rl.cfg.trustedProxies) with
  | none => next ctx
  | some sec =>
    return (Response.error ctx.req.requestId 429 "rate_limited" "too many requests")
      |>.withHeader "retry-after" (toString sec)

end RateLimiter

end LeanWeb
