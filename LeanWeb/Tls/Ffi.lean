namespace LeanWeb.Tls

/-! 對應 `tls/c/leanweb_tls.c` 與 Rust 的 `leantls`（rustls）。
    TLS 狀態機在 Rust 中；Lean 只負責把位元組在 socket 與 session 之間搬運。 -/

/-- 建立客戶端 session。`caFile` 為空字串時使用內建的 Mozilla 根憑證。 -/
@[extern "leanweb_tls_client_new"]
opaque clientNew (host : @& String) (caFile : @& String) : IO UInt64

/-- 建立伺服器端 session（PEM 格式的憑證鏈與私鑰）。 -/
@[extern "leanweb_tls_server_new"]
opaque serverNew (certFile : @& String) (keyFile : @& String) : IO UInt64

@[extern "leanweb_tls_free"]
opaque free (h : UInt64) : IO Unit

/-- 餵入從 socket 收到的密文。 -/
@[extern "leanweb_tls_feed"]
opaque feed (h : UInt64) (data : @& ByteArray) : IO Unit

/-- 取出待送往 socket 的密文（取出後清空）。 -/
@[extern "leanweb_tls_outgoing"]
opaque outgoing (h : UInt64) : IO ByteArray

/-- 加密應用資料（結果放入待送緩衝區，需再呼叫 `outgoing`）。 -/
@[extern "leanweb_tls_write"]
opaque write (h : UInt64) (data : @& ByteArray) : IO Unit

/-- 取出已解密的應用資料（取出後清空）。 -/
@[extern "leanweb_tls_plain"]
opaque plain (h : UInt64) : IO ByteArray

/-- 狀態位元：bit0 握手中、bit1 對方已關閉、bit2 需要更多密文。 -/
@[extern "leanweb_tls_state"]
opaque state (h : UInt64) : IO UInt32

def stateHandshaking (s : UInt32) : Bool := (s &&& 1) != 0
def statePeerClosed (s : UInt32) : Bool := (s &&& 2) != 0

end LeanWeb.Tls
