import LeanWeb.App
import Lean.Data.Json
import Std.Sync
import Std.Time
import LeanWeb.Util

/-! 可觀測性：request id、結構化日誌與 Prometheus 指標。 -/

open Lean

namespace LeanWeb

/-- 產生 16 個隨機位元組的十六進位 request id。 -/
def newRequestId : IO String := do
  let bytes ← IO.getRandomBytes 16
  return String.join (bytes.toList.map fun b =>
    let n := b.toNat
    natToHex (n / 16) ++ natToHex (n % 16))

/-- 延遲直方圖的毫秒上界；最後一個桶為 `+Inf`。 -/
def latencyBucketsMs : Array Nat := #[1, 5, 10, 25, 50, 100, 250, 500, 1000, 2500, 5000, 10000]

/-- 指標的共享狀態（由 `Metrics` 的鎖保護）。 -/
structure MetricsState where
  total : Nat := 0
  status : Array (Nat × Nat) := #[]
  /-- 每個延遲桶的請求數；索引等於 `latencyBucketsMs.size` 者為 `+Inf`。 -/
  latency : Array Nat := #[]
  latencySumUs : Nat := 0
  activeConnections : Nat := 0

/-- Prometheus 指標。指標端點本身也會被計入請求數。 -/
structure Metrics where
  state : Std.Mutex MetricsState

namespace Metrics

def new : IO Metrics := do
  return { state := ← Std.Mutex.new {
    latency := Array.replicate (latencyBucketsMs.size + 1) 0 } }

private def bumpStatus (a : Array (Nat × Nat)) (code : Nat) : Array (Nat × Nat) :=
  match a.findIdx? (fun p => p.1 == code) with
  | some i => a.set! i (code, (a[i]!).2 + 1)
  | none => a.push (code, 1)

private def bucketIndex (ms : Nat) : Nat :=
  Id.run do
    let mut idx := latencyBucketsMs.size
    for i in [0:latencyBucketsMs.size] do
      if ms <= latencyBucketsMs[i]! then
        idx := i
        break
    return idx

/-- 記錄一個已完成的請求。 -/
def record (m : Metrics) (status : Nat) (durationUs : Nat) : IO Unit :=
  m.state.atomically do
    let s ← get
    let idx := bucketIndex (durationUs / 1000)
    let latency := s.latency.set! idx (s.latency[idx]! + 1)
    set { s with
      total := s.total + 1
      status := bumpStatus s.status status
      latency := latency
      latencySumUs := s.latencySumUs + durationUs }

/-- 更新目前連線數（由 `ServerConfig.onActiveConnections` 呼叫）。 -/
def setActiveConnections (m : Metrics) (n : Nat) : IO Unit :=
  m.state.atomically do
    let s ← get
    set { s with activeConnections := n }

/-- 輸出 Prometheus text exposition format（0.0.4）。 -/
def renderPrometheus (m : Metrics) (wsClients : Nat) : IO String := do
  let s ← m.state.atomically get
  let mut out := ""
  out := out ++ "# HELP leanweb_requests_total Total HTTP requests handled.\n"
  out := out ++ "# TYPE leanweb_requests_total counter\n"
  out := out ++ s!"leanweb_requests_total {s.total}\n"
  out := out ++ "# HELP leanweb_responses_total HTTP responses by status code.\n"
  out := out ++ "# TYPE leanweb_responses_total counter\n"
  for (code, n) in s.status do
    out := out ++ "leanweb_responses_total{status=\"" ++ toString code ++ "\"} " ++ toString n ++ "\n"
  out := out ++ "# HELP leanweb_request_duration_seconds Request latency in seconds.\n"
  out := out ++ "# TYPE leanweb_request_duration_seconds histogram\n"
  let mut cumulative := 0
  for i in [0:latencyBucketsMs.size] do
    cumulative := cumulative + s.latency[i]!
    let le := (latencyBucketsMs[i]!).toFloat / 1000.0
    out := out ++ "leanweb_request_duration_seconds_bucket{le=\"" ++ toString le ++ "\"} " ++ toString cumulative ++ "\n"
  let infCount := cumulative + s.latency[latencyBucketsMs.size]!
  out := out ++ "leanweb_request_duration_seconds_bucket{le=\"+Inf\"} " ++ toString infCount ++ "\n"
  out := out ++ s!"leanweb_request_duration_seconds_sum {s.latencySumUs.toFloat / 1000000.0}\n"
  out := out ++ s!"leanweb_request_duration_seconds_count {s.total}\n"
  out := out ++ "# HELP leanweb_active_connections Current accepted TCP connections.\n"
  out := out ++ "# TYPE leanweb_active_connections gauge\n"
  out := out ++ s!"leanweb_active_connections {s.activeConnections}\n"
  out := out ++ "# HELP leanweb_websocket_clients Current WebSocket clients.\n"
  out := out ++ "# TYPE leanweb_websocket_clients gauge\n"
  out := out ++ s!"leanweb_websocket_clients {wsClients}\n"
  return out

end Metrics

/-- 結構化日誌中介層：為每個請求指派／沿用 request id、記錄 JSON 日誌與指標，
    並在回應加上 `x-request-id`。 -/
def structuredLogging (metrics : Option Metrics) : Middleware := fun next ctx => do
  let provided := trimStr ((ctx.req.header? "x-request-id").getD "")
  let id ← if provided.isEmpty then newRequestId else pure provided
  let t0 ← IO.monoNanosNow
  let recordAndLog (status : Nat) : IO Unit := do
    let t1 ← IO.monoNanosNow
    let durationUs := (t1 - t0) / 1000
    let durationMs := durationUs / 1000
    if let some m := metrics then m.record status durationUs
    let now ← Std.Time.Timestamp.now
    IO.println (Json.compress (Json.mkObj [
      ("time", toJson (toString now)),
      ("request_id", toJson id),
      ("method", toJson ctx.req.method),
      ("path", toJson ctx.req.path),
      ("status", toJson status),
      ("duration_ms", toJson durationMs)]))
  let resp ← try
      next ctx
    catch e =>
      recordAndLog 500
      throw e
  recordAndLog resp.status
  return (resp.withHeader "x-request-id" id)

end LeanWeb
