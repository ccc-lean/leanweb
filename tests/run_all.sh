#!/bin/sh
# 一鍵執行 leanweb 的全部測試：加密單元測試、HTTP、WebSocket，以及（若有 openssl）經 TLS 代理的 HTTPS/WSS。
# 需要：Lean 4.36.0（elan）、Python 3 與 `pip install websockets`。
set -e
cd "$(dirname "$0")/.."
lake build demo cryptotest
lake exe cryptotest
PORT=18080
lake exe demo $PORT > /tmp/leanweb-demo.log 2>&1 &
SERVER=$!
sleep 5
python3 tests/test_http.py $PORT
python3 tests/test_ws.py $PORT
TLS_PORT=18443
if command -v openssl >/dev/null 2>&1; then
  openssl req -x509 -newkey rsa:2048 -nodes -keyout /tmp/leanweb-key.pem -out /tmp/leanweb-cert.pem \
    -days 1 -subj "/CN=localhost" 2>/dev/null
  python3 tests/tls_proxy.py $TLS_PORT $PORT /tmp/leanweb-cert.pem /tmp/leanweb-key.pem &
  PROXY=$!
  sleep 2
  python3 tests/test_https.py $TLS_PORT
  kill $PROXY 2>/dev/null || true
fi
kill $SERVER 2>/dev/null || true
echo "all leanweb tests finished"
