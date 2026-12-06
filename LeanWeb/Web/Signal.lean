namespace LeanWeb

/-- 註冊 SIGTERM / SIGINT 處理器（只設定旗標）。對應 `tls/c/leanweb_tls.c`。 -/
@[extern "leanweb_install_stop_handler"]
opaque installStopHandler : IO Unit

/-- 是否已收到停止信號。 -/
@[extern "leanweb_stop_requested"]
opaque stopRequested : IO Bool

end LeanWeb
