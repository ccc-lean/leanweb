#!/bin/sh
# 一鍵執行 leanweb 的全部測試。
# 需要：Lean 4.36.0（elan）、Rust（cargo）、cc、Python 3 與 `pip install websockets`、openssl。
set -e
cd "$(dirname "$0")/.."
# 任何情況下退出都清理背景伺服器，避免殘留程序佔用埠
trap 'kill $(jobs -p) 2>/dev/null || true' EXIT

# 殺掉仍佔用指定埠的殘留程序（前一次執行異常中止時可能留下），避免「address already in use」
# 殺掉仍佔用指定埠的殘留程序（前一次執行異常中止時可能留下）。同時支援 macOS（lsof）與 Linux（ss）。
free_port() {
  if command -v lsof >/dev/null 2>&1; then
    for pid in $(lsof -ti "tcp:$1" -sTCP:LISTEN 2>/dev/null); do kill -9 $pid 2>/dev/null || true; done
  elif command -v ss >/dev/null 2>&1; then
    for pid in $(ss -ltnp 2>/dev/null | grep ":$1 " | sed -n 's/.*pid=\([0-9]*\).*/\1/p'); do kill -9 $pid 2>/dev/null || true; done
  fi
  sleep 0.5
  # 若埠仍被佔用，立刻中止，避免舊程序悄悄接手測試（這正是先前測試結果失真的原因）
  if python3 -c "import socket,sys; s=socket.socket(); sys.exit(0 if s.connect_ex(('127.0.0.1', $1)) == 0 else 1)"; then
    echo "ERROR: port $1 is still in use by another process; stop it and rerun" >&2
    exit 1
  fi
}

sh tls/build.sh
lake build demo crawl webapp cryptotest clienttest
lake exe cryptotest

# 1. 伺服器：HTTP 與 WebSocket（預設設定）
PORT=18080
free_port $PORT
./.lake/build/bin/demo $PORT > /tmp/leanweb-demo.log 2>&1 &
SERVER=$!
sleep 5
python3 tests/test_http.py $PORT
python3 tests/test_ws.py $PORT

# 1b. HTTP 解析器的安全強化（v1.1）與 chunked 請求主體（v1.2）
python3 tests/test_http_parser.py $PORT

# 1c. 串流回應（chunked 輸出）與 SSE（v1.2）
python3 tests/test_streaming.py $PORT

# 2. 爬蟲端到端測試（使用同一個伺服器的 /page/:n）
./.lake/build/bin/crawl http://127.0.0.1:$PORT/page/1 20 0 1 > /dev/null 2>&1 || true
python3 tests/test_crawl.py ./.lake/build/bin/crawl $PORT

# 3. 原生 TLS（rustls）：HTTPS/WSS 與 client 的 HTTPS
TLS_DIR=/tmp/leanweb-tls
sh tests/make_test_certs.sh $TLS_DIR > /dev/null
TLS_PORT=18443
CHUNK_PORT=18220
free_port $TLS_PORT
free_port $CHUNK_PORT
./.lake/build/bin/demo $TLS_PORT 30000 1024 300000 $TLS_DIR/chain.pem $TLS_DIR/key.pem > /tmp/leanweb-tls.log 2>&1 &
TLS_SERVER=$!
python3 tests/chunked_server.py $CHUNK_PORT > /tmp/leanweb-chunked.log 2>&1 &
CHUNK=$!
sleep 5
python3 tests/test_tls.py $TLS_PORT $TLS_DIR/ca.pem
./.lake/build/bin/clienttest http://127.0.0.1:$CHUNK_PORT https://127.0.0.1:$TLS_PORT $TLS_DIR/ca.pem
kill $CHUNK $TLS_SERVER 2>/dev/null || true

# 3b. 留言板範例：每個測試使用獨立的伺服器（避免資料量互相影響）
start_webapp() {
  free_port $1
  ./.lake/build/bin/webapp $1 "${2:-examples/webapp/public}" > /tmp/leanweb-webapp-$1.log 2>&1 &
  echo $!
  sleep 4
}
WEBAPP_PORT=18500
W=$(start_webapp $WEBAPP_PORT)
python3 tests/test_webapp.py $WEBAPP_PORT
kill $W 2>/dev/null || true

# 靜態檔案 ETag / 304 / Range（用暫存目錄放入小檔與 1 MiB 大檔）
STATIC_PORT=$((WEBAPP_PORT+4))
STATIC_DIR=/tmp/leanweb-static
rm -rf "$STATIC_DIR"
mkdir -p "$STATIC_DIR"
python3 -c "import sys; d=sys.argv[1]; open(d+'/small.txt','wb').write(b'hello etag'); open(d+'/big.bin','wb').write(bytes(i%256 for i in range(1024*1024)))" "$STATIC_DIR"
W=$(start_webapp $STATIC_PORT "$STATIC_DIR")
python3 tests/test_static.py $STATIC_PORT
kill $W 2>/dev/null || true

W=$(start_webapp $((WEBAPP_PORT+1)))
python3 tests/test_slow_client.py $((WEBAPP_PORT+1))
python3 tests/test_cors.py $((WEBAPP_PORT+1))
kill $W 2>/dev/null || true

# v1.3：結構化日誌、request id、/metrics 與持久化留言儲存（腳本自行啟動與重啟伺服器）
OBS_PORT=18600
free_port $OBS_PORT
python3 tests/test_observability.py ./.lake/build/bin/webapp $OBS_PORT

# v1.4：路由群組、型別化參數、統一錯誤格式、OpenAPI、session/CSRF
# （每個測試使用獨立埠的 webapp；session secret 固定，讓測試能驗證簽章與偽造過期 cookie）
V14_PORT=$((WEBAPP_PORT+5))
free_port $V14_PORT
./.lake/build/bin/webapp $V14_PORT > /tmp/leanweb-webapp-v14.log 2>&1 &
V14_SERVER=$!
sleep 4
python3 tests/test_v14.py $V14_PORT
V14S_PORT=$((WEBAPP_PORT+6))
free_port $V14S_PORT
LEANWEB_SESSION_SECRET=00112233445566778899aabbccddeeff ./.lake/build/bin/webapp $V14S_PORT > /tmp/leanweb-webapp-session.log 2>&1 &
V14S_SERVER=$!
sleep 4
LEANWEB_SESSION_SECRET=00112233445566778899aabbccddeeff python3 tests/test_session.py $V14S_PORT
kill $V14_SERVER $V14S_SERVER 2>/dev/null || true

# v1.5：限流、可信代理與安全標頭（腳本自行啟動多個實例）
SEC_PORT=$((WEBAPP_PORT+7))
free_port $SEC_PORT
python3 tests/test_security.py ./.lake/build/bin/webapp $SEC_PORT

# 分頁測試需要乾淨的伺服器（會建立 210 則留言）
W=$(start_webapp $((WEBAPP_PORT+3)))
python3 tests/test_pagination.py $((WEBAPP_PORT+3))
kill $W 2>/dev/null || true

if python3 -c "import playwright" 2>/dev/null; then
  W=$(start_webapp $((WEBAPP_PORT+2)))
  python3 tests/e2e_browser.py $((WEBAPP_PORT+2)) /tmp/leanweb-webapp-e2e.png
  kill $W 2>/dev/null || true
else
  echo "SKIP browser e2e: pip install playwright && playwright install chromium"
fi

# 3c. 請求總時限與優雅關閉（v1.1，測試腳本自行啟動伺服器）
python3 tests/test_lifecycle.py ./.lake/build/bin/demo 19300

# 4. 閒置逾時與連線上限（不同的伺服器參數：HTTP 閒置 3s、最多 2 條、WebSocket 閒置 3s）
LIMIT_PORT=18100
free_port $LIMIT_PORT
./.lake/build/bin/demo $LIMIT_PORT 3000 2 3000 > /tmp/leanweb-limits.log 2>&1 &
LIMIT_SERVER=$!
sleep 4
python3 tests/test_limits.py $LIMIT_PORT
kill $LIMIT_SERVER 2>/dev/null || true
echo "all leanweb tests finished"
