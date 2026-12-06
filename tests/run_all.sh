#!/bin/sh
# 一鍵執行 leanweb 的全部測試。
# 需要：Lean 4.36.0（elan）、Rust（cargo）、cc、Python 3 與 `pip install websockets`、openssl。
set -e
cd "$(dirname "$0")/.."
# 任何情況下退出都清理背景伺服器，避免殘留程序佔用埠
trap 'kill $(jobs -p) 2>/dev/null || true' EXIT
sh tls/build.sh
lake build demo crawl webapp cryptotest clienttest
lake exe cryptotest

# 1. 伺服器：HTTP 與 WebSocket（預設設定）
PORT=18080
./.lake/build/bin/demo $PORT > /tmp/leanweb-demo.log 2>&1 &
SERVER=$!
sleep 5
python3 tests/test_http.py $PORT
python3 tests/test_ws.py $PORT

# 2. 爬蟲端到端測試（使用同一個伺服器的 /page/:n）
./.lake/build/bin/crawl http://127.0.0.1:$PORT/page/1 20 0 1 > /dev/null 2>&1 || true
python3 tests/test_crawl.py ./.lake/build/bin/crawl $PORT

# 3. 原生 TLS（rustls）：HTTPS/WSS 與 client 的 HTTPS
TLS_DIR=/tmp/leanweb-tls
sh tests/make_test_certs.sh $TLS_DIR > /dev/null
TLS_PORT=18443
CHUNK_PORT=18220
./.lake/build/bin/demo $TLS_PORT 30000 1024 300000 $TLS_DIR/chain.pem $TLS_DIR/key.pem > /tmp/leanweb-tls.log 2>&1 &
TLS_SERVER=$!
python3 tests/chunked_server.py $CHUNK_PORT > /tmp/leanweb-chunked.log 2>&1 &
CHUNK=$!
sleep 5
python3 tests/test_tls.py $TLS_PORT $TLS_DIR/ca.pem
./.lake/build/bin/clienttest http://127.0.0.1:$CHUNK_PORT https://127.0.0.1:$TLS_PORT $TLS_DIR/ca.pem
kill $CHUNK $TLS_SERVER 2>/dev/null || true

# 3b. 留言板範例：靜態前端、REST、表單、WebSocket 廣播，以及（若可用）無頭瀏覽器端到端測試
WEBAPP_PORT=18500
./.lake/build/bin/webapp $WEBAPP_PORT > /tmp/leanweb-webapp.log 2>&1 &
WEBAPP=$!
sleep 4
python3 tests/test_webapp.py $WEBAPP_PORT
if python3 -c "import playwright" 2>/dev/null; then
  python3 tests/e2e_browser.py $WEBAPP_PORT /tmp/leanweb-webapp-e2e.png
else
  echo "SKIP browser e2e: pip install playwright && playwright install chromium"
fi
kill $WEBAPP 2>/dev/null || true

# 4. 閒置逾時與連線上限（不同的伺服器參數：HTTP 閒置 3s、最多 2 條、WebSocket 閒置 3s）
LIMIT_PORT=18100
./.lake/build/bin/demo $LIMIT_PORT 3000 2 3000 > /tmp/leanweb-limits.log 2>&1 &
LIMIT_SERVER=$!
sleep 4
python3 tests/test_limits.py $LIMIT_PORT
kill $LIMIT_SERVER 2>/dev/null || true
echo "all leanweb tests finished"
