import Lake
open Lake DSL

package leanweb

@[default_target]
lean_lib LeanWeb

lean_exe demo where
  root := `examples.Demo

lean_exe cryptotest where
  root := `tests.CryptoTest
