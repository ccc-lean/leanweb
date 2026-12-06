import Lake
open Lake DSL

package leanweb

@[default_target]
lean_lib LeanWeb

/-- TLS 後端（rustls）的連結參數。需先執行 `sh tls/build.sh` 產生靜態函式庫。 -/
def tlsLinkArgs : Array String :=
  let d := (__dir__ : System.FilePath).toString ++ "/tls"
  let base := #["-L" ++ d ++ "/build", "-L" ++ d ++ "/target/release",
    "-lleanweb_tls_shim", "-lleantls"]
  -- Linux（glibc）需要明確連結 pthread、dl、m；macOS 的 libSystem 已包含這些符號，
  -- 沒有獨立的 libpthread / libdl / libm，連結時加上會失敗。
  if System.Platform.isOSX then base else base ++ #["-lpthread", "-ldl", "-lm"]

lean_exe demo where
  root := `examples.Demo
  moreLinkArgs := tlsLinkArgs

lean_exe crawl where
  root := `examples.Crawl
  moreLinkArgs := tlsLinkArgs

lean_exe clienttest where
  root := `tests.ClientTest
  moreLinkArgs := tlsLinkArgs

lean_exe cryptotest where
  root := `tests.CryptoTest
  moreLinkArgs := tlsLinkArgs

lean_exe webapp where
  root := `examples.WebApp
  moreLinkArgs := tlsLinkArgs
