import Std.Sync

namespace LeanWeb

/-- 每條 WebSocket 連線的有界輸出佇列。
    寫入端（HTTP 處理器、Hub 廣播）只做佇列操作、不碰 socket；
    由專屬的 writer 執行緒阻塞取出並送出。佇列滿了就拒絕（慢客戶端策略）。 -/
structure Outbox where
  state : Std.Mutex (Array ByteArray × Bool)   -- (待送訊框, 是否已關閉)
  cv : Std.Condvar
  limit : Nat

namespace Outbox

def new (limit : Nat) : BaseIO Outbox := do
  return { state := ← Std.Mutex.new (#[], false), cv := ← Std.Condvar.new, limit := limit }

/-- 加入一個訊框。佇列已滿或已關閉時回傳 false（不阻塞）。 -/
def push (o : Outbox) (frame : ByteArray) : IO Bool :=
  o.state.atomically do
    let (q, closed) ← get
    if closed || q.size >= o.limit then
      return false
    set (q.push frame, closed)
    o.cv.notifyOne
    return true

/-- 阻塞取出下一個訊框；佇列為空且已關閉時回傳 none。 -/
def pop (o : Outbox) : IO (Option ByteArray) :=
  o.state.atomicallyOnce o.cv
    (do
      let (q, closed) ← get
      return !q.isEmpty || closed)
    (do
      let (q, closed) ← get
      if q.isEmpty then
        return none
      set (q.extract 1 q.size, closed)
      return q[0]?)

/-- 關閉佇列：不再接受新訊框，並喚醒 writer 讓它結束。 -/
def close (o : Outbox) : IO Unit :=
  o.state.atomically do
    let (q, _) ← get
    set (q, true)
    o.cv.notifyAll

end Outbox
end LeanWeb
