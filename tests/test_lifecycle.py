"""v1.1：請求總時限與優雅關閉。由本腳本自行啟動伺服器（才能控制信號與環境變數）。
用法：python3 tests/test_lifecycle.py <demo 執行檔> <連接埠>"""
import os
import signal
import socket
import subprocess
import sys
import time

BIN, PORT = sys.argv[1], int(sys.argv[2])
results = []


def check(name, ok, detail=""):
    results.append(bool(ok))
    print(("PASS" if ok else "FAIL"), name, detail)


def wait_port(port, limit=10):
    end = time.time() + limit
    while time.time() < end:
        try:
            socket.create_connection(("127.0.0.1", port), timeout=0.5).close()
            return True
        except OSError:
            time.sleep(0.1)
    return False


env = dict(os.environ, LEANWEB_REQUEST_TIMEOUT_MS="2000", LEANWEB_SHUTDOWN_TIMEOUT_MS="2000")
proc = subprocess.Popen([BIN, str(PORT)], env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
check("server started", wait_port(PORT))

# 1. 慢速請求：每 0.4 秒送 1 個位元組，總共 10 秒。總時限 2 秒，伺服器應在約 2–3 秒內關閉連線
def peer_closed(sock):
    """非阻塞讀取：收到 EOF（對方關閉）回傳 True。"""
    sock.setblocking(False)
    try:
        return sock.recv(1) == b""
    except BlockingIOError:
        return False
    except (ConnectionResetError, BrokenPipeError):
        return True
    finally:
        sock.setblocking(True)


s = socket.create_connection(("127.0.0.1", PORT))
t0 = time.time()
closed_after = None
s.sendall(b"GET / HTTP/1.1\r\nHost: x\r\n")
for ch in b"X-Slow: abcdefghijklmnopqrstuvwxyz":
    if peer_closed(s):
        closed_after = time.time() - t0
        break
    try:
        s.sendall(bytes([ch]))
    except (BrokenPipeError, ConnectionResetError):
        closed_after = time.time() - t0
        break
    time.sleep(0.4)
if closed_after is None and peer_closed(s):
    closed_after = time.time() - t0
s.close()
check("slow request closed by total deadline (not idle timeout)",
      closed_after is not None and closed_after < 6, f"closed after {closed_after and round(closed_after,1)}s")

# 2. 優雅關閉：一條 keep-alive 連線仍開著（算作進行中），收到 SIGTERM 後應排空後退出
ka = socket.create_connection(("127.0.0.1", PORT))
ka.settimeout(5)
ka.sendall(b"GET /hello/bye HTTP/1.1\r\nHost: x\r\n\r\n")
first = ka.recv(4096)
check("in-flight keep-alive request answered before shutdown", first.startswith(b"HTTP/1.1 200"))
t1 = time.time()
proc.send_signal(signal.SIGTERM)
# 排空期間的新連線：應立即得到 503（而不是卡在 backlog 等逾時）
time.sleep(0.3)
probe_t = time.time()
try:
    probe = socket.create_connection(("127.0.0.1", PORT), timeout=3)
    probe.sendall(b"GET /hello/new HTTP/1.1\r\nHost: x\r\n\r\n")
    probe.settimeout(3)
    resp = probe.recv(4096)
    probe.close()
    check("new connection during drain gets 503 quickly",
          resp.startswith(b"HTTP/1.1 503") and time.time() - probe_t < 2,
          f"{resp.split(chr(13).encode())[0][:40]!r} in {time.time() - probe_t:.2f}s")
except OSError as e:
    check("new connection during drain gets 503 quickly", False, str(e))
try:
    rc = proc.wait(timeout=10)
except subprocess.TimeoutExpired:
    rc = None
elapsed = time.time() - t1
out = proc.stdout.read().decode(errors="replace") if proc.stdout else ""
ka.close()
check("server exits after SIGTERM within shutdown timeout", rc == 0 and elapsed < 6, f"rc={rc} after {elapsed:.1f}s")
check("shutdown is logged", "shutting down" in out and "stopped" in out, out.strip().splitlines()[-1] if out.strip() else "")

failed = results.count(False)
print(f"\n{len(results)} checks, {failed} failed")
sys.exit(1 if failed else 0)
