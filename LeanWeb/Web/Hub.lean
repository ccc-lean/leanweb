import LeanWeb.Web.WebSocket
import Std.Sync

namespace LeanWeb

/-- WebSocket 廣播中心：管理所有已連線的客戶端。
    所有對 socket 的寫入都在同一把鎖下進行，避免不同執行緒的訊框交錯。 -/
structure Hub where
  state : Std.Mutex (Nat × Array (Nat × WSConn))

namespace Hub

def new : IO Hub := do
  return { state := ← Std.Mutex.new (0, #[]) }

/-- 加入一條連線，回傳其 id。 -/
def join (h : Hub) (ws : WSConn) : IO Nat :=
  h.state.atomically do
    let (next, cs) ← get
    set (next + 1, cs.push (next, ws))
    return next

/-- 移除一條連線。 -/
def leave (h : Hub) (id : Nat) : IO Unit :=
  h.state.atomically do
    let (next, cs) ← get
    set (next, cs.filter fun p => p.1 != id)

def size (h : Hub) : IO Nat :=
  h.state.atomically do
    return (← get).2.size

/-- 把文字訊息送給所有連線（非阻塞：只放入各連線的輸出佇列）；佇列滿的慢客戶端會被斷開並移除。 -/
def broadcast (h : Hub) (msg : String) : IO Unit :=
  h.state.atomically do
    let (next, cs) ← get
    let mut alive : Array (Nat × WSConn) := #[]
    for (id, ws) in cs do
      try
        ws.sendText msg
        alive := alive.push (id, ws)
      catch _ =>
        -- 寫入失敗或佇列已滿（慢客戶端）：關閉其佇列並移出清單
        ws.outbox.close
    set (next, alive)

end Hub
end LeanWeb
