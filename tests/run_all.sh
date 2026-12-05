#!/bin/sh
# 一鍵執行 leanweb 的全部測試。
# 需要：Lean 4.36.0（elan）、Python 3 與 `pip install websockets`；HTTPS 測試另需 `openssl` 與 `curl`。
set -e
cd "$(dirname "$0")/.."
lake build demo crawl cryptotest clienttest
lake exe cryptotest

# 1. 伺服器：HTTP 與 WebSocket（預設設定）
PORT=18080
lake exe demo $PORT > /tmp/leanweb-demo.log 2>&1 &
SERVER=$!
sleep 5
python3 tests/test_http.py $PORT
python3 tests/test_ws.py $PORT

# 2. 爬蟲端到端測試（使用同一個伺服器的 /page/:n）
./.lake/build/bin/crawl http://127.0.0.1:$PORT/page/1 20 0 1 > /dev/null 2>&1 || true
python3 tests/test_crawl.py ./.lake/build/bin/crawl $PORT

# 3. HTTPS（經 TLS 代理）與 client 即時測試
TLS_PORT=18443
CHUNK_PORT=18220
python3 tests/chunked_server.py $CHUNK_PORT > /tmp/leanweb-chunked.log 2>&1 &
CHUNK=$!
if command -v openssl >/dev/null 2>&1; then
  openssl req -x509 -newkey rsa:2048 -nodes -keyout /tmp/leanweb-key.pem -out /tmp/leanweb-cert.pem \
    -days 1 -subj "/CN=localhost" 2>/dev/null
  python3 tests/tls_proxy.py $TLS_PORT $PORT /tmp/leanweb-cert.pem /tmp/leanweb-key.pem &
  PROXY=$!
  sleep 2
  python3 tests/test_https.py $TLS_PORT
  ./.lake/build/bin/clienttest http://127.0.0.1:$CHUNK_PORT https://127.0.0.1:$TLS_PORT
  kill $PROXY 2>/dev/null || true
else
  ./.lake/build/bin/clienttest http://127.0.0.1:$CHUNK_PORT
fi
kill $CHUNK 2>/dev/null || true
kill $SERVER 2>/dev/null || true

# 4. 閒置逾時與連線上限（不同的伺服器參數：HTTP 閒置 3s、最多 2 條、WebSocket 閒置 3s）
LIMIT_PORT=18100
lake exe demo $LIMIT_PORT 3000 2 3000 > /tmp/leanweb-limits.log 2>&1 &
LIMIT_SERVER=$!
sleep 4
python3 tests/test_limits.py $LIMIT_PORT
kill $LIMIT_SERVER 2>/dev/null || true
echo "all leanweb tests finished"
