#!/bin/sh
# 建置 TLS 後端：Rust（rustls）靜態函式庫 + Lean FFI 薄包裝（C）。
# 需要：cargo（Rust 1.8x 以上）、cc、以及 lean（用來找到 lean.h）。
set -e
cd "$(dirname "$0")"
cargo build --release --quiet
LEAN_INC="$(lean --print-prefix)/include"
mkdir -p build
cc -c -fPIC -O2 -I"$LEAN_INC" c/leanweb_tls.c -o build/leanweb_tls.o
rm -f build/libleanweb_tls_shim.a
ar rcs build/libleanweb_tls_shim.a build/leanweb_tls.o
# Lake 不會追蹤這個靜態函式庫的變化：強制下次連結時重新產生可執行檔，確保使用最新的 TLS 程式碼
rm -f ../.lake/build/bin/demo ../.lake/build/bin/crawl ../.lake/build/bin/clienttest ../.lake/build/bin/cryptotest
echo "built: tls/target/release/libleantls.a, tls/build/libleanweb_tls_shim.a"
