"""leanweb 閒置逾時與連線上限測試。
伺服器需以 `lake exe demo PORT 3000 2 3000` 啟動（HTTP 閒置 3s、最多 2 條連線、WebSocket 閒置 3s）。
用法：python3 tests/test_limits.py PORT"""
import asyncio
import socket
import sys
import time

import websockets

PORT = int(sys.argv[1])
results = []


def check(name, ok, detail=""):
    results.append(bool(ok))
    print(("PASS" if ok else "FAIL"), name, detail)


def connect():
    s = socket.create_connection(("127.0.0.1", PORT))
    s.settimeout(10)
    return s


def wait_closed(s, limit):
    """回傳伺服器關閉連線所需時間（秒），超過 limit 則回傳 None。"""
    start = time.time()
    try:
        while time.time() - start < limit:
            data = s.recv(65536)
            if not data:
                return time.time() - start
    except socket.timeout:
        pass
    except ConnectionResetError:
        # macOS 有時以 RST 結束（伺服器送出 503 後立即關閉），視同已關閉
        return time.time() - start
    return None


# 1. 閒置連線會被關閉，且不會太早關閉
s = connect()
t = wait_closed(s, 10)
check("idle connection closed after timeout", t is not None and 2.0 <= t <= 6.0, f"closed after {t:.2f}s" if t else "not closed")
s.close()

# 2. 只送了一半的請求也會逾時（防 slowloris 的基本保護）
s = connect()
s.sendall(b"GET /hello")
t = wait_closed(s, 10)
check("partial request times out", t is not None and 2.0 <= t <= 6.0, f"closed after {t:.2f}s" if t else "not closed")
s.close()

# 3. 正常的 keep-alive 請求不會被誤殺
s = connect()
s.sendall(b"GET /hello/one HTTP/1.1\r\nHost: x\r\n\r\n")
time.sleep(0.5)
s.sendall(b"GET /hello/two HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
data = b""
try:
    while True:
        chunk = s.recv(65536)
        if not chunk:
            break
        data += chunk
except (socket.timeout, ConnectionResetError):
    pass
s.close()
check("keep-alive requests within timeout succeed", data.count(b"HTTP/1.1 200") == 2)

# 4. 連線上限：兩條閒置連線佔滿名額後，第三條應立即收到 503
c1 = connect()
c2 = connect()
time.sleep(0.3)
c3 = connect()
c3.sendall(b"GET /hello/x HTTP/1.1\r\nHost: x\r\n\r\n")
resp = b""
try:
    while True:
        chunk = c3.recv(65536)
        if not chunk:
            break
        resp += chunk
except (socket.timeout, ConnectionResetError):
    pass
c3.close()
check("third connection gets 503 when at limit", resp.startswith(b"HTTP/1.1 503"), resp[:30])

# 5. 釋放名額後，新連線可以正常服務
c1.close()
time.sleep(0.5)
c4 = connect()
c4.sendall(b"GET /hello/after HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
resp = recv_all = b""
try:
    while True:
        chunk = c4.recv(65536)
        if not chunk:
            break
        resp += chunk
except (socket.timeout, ConnectionResetError):
    pass
c4.close()
check("connection accepted again after a slot is freed", resp.startswith(b"HTTP/1.1 200") and b"hello, after!" in resp)
c2.close()


async def ws_tests():
    # 6. WebSocket 閒置超過逾時會被關閉
    async with websockets.connect(f"ws://127.0.0.1:{PORT}/ws", ping_interval=None) as ws:
        start = time.time()
        try:
            await asyncio.wait_for(ws.recv(), timeout=10)
            closed_after = None
        except websockets.exceptions.ConnectionClosed:
            closed_after = time.time() - start
        except asyncio.TimeoutError:
            closed_after = None
    check("idle websocket closed after timeout",
          closed_after is not None and 2.0 <= closed_after <= 6.0,
          f"closed after {closed_after:.2f}s" if closed_after else "not closed")

    # 7. 持續有活動的 WebSocket 不會被中斷（閒置計時器每次讀取都會重設）
    async with websockets.connect(f"ws://127.0.0.1:{PORT}/ws", ping_interval=None) as ws:
        ok = True
        for i in range(6):
            await asyncio.sleep(1.0)
            await ws.send(f"tick{i}")
            ok &= (await ws.recv()) == f"tick{i}"
        check("active websocket survives longer than the idle timeout", ok)


asyncio.run(ws_tests())

failed = results.count(False)
print(f"\n{len(results)} checks, {failed} failed")
sys.exit(1 if failed else 0)
