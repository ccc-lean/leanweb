"""v1.2：串流回應（chunked 輸出）與 Server-Sent Events。
用法：python3 tests/test_streaming.py <連接埠>（伺服器：demo，提供 /stream 與 /sse）"""
import http.client
import shutil
import socket
import subprocess
import sys
import time

PORT = int(sys.argv[1])
results = []


def check(name, ok, detail=""):
    results.append(bool(ok))
    print(("PASS" if ok else "FAIL"), name, detail)


# --- chunked 輸出：http.client 會自動解碼 ---
c = http.client.HTTPConnection("127.0.0.1", PORT, timeout=10)
c.request("GET", "/stream")
r = c.getresponse()
body = r.read()
hs = {k.lower(): v for k, v in r.getheaders()}
c.close()
check("streaming response is chunked",
      r.status == 200 and hs.get("transfer-encoding", "").lower() == "chunked",
      f"{r.status} {hs.get('transfer-encoding', '')}")
check("streaming body concatenated", body == b"alphabetagamma", body)

# --- SSE：直接解析 chunked 框架，確認事件是逐段抵達而非一次送出 ---
s = socket.create_connection(("127.0.0.1", PORT), timeout=10)
s.sendall(b"GET /sse HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
f = s.makefile("rb")
status_line = f.readline().decode(errors="replace")
headers = {}
while True:
    line = f.readline()
    if line in (b"\r\n", b"\n", b""):
        break
    k, _, v = line.decode(errors="replace").partition(":")
    headers[k.strip().lower()] = v.strip()

chunks = []
t0 = time.time()
while True:
    size_line = f.readline()
    if not size_line:
        break
    size = int(size_line.strip().split(b";")[0] or b"0", 16)
    if size == 0:
        while True:
            trailer = f.readline()
            if trailer in (b"\r\n", b"\n", b""):
                break
        break
    data = f.read(size)
    f.read(2)
    chunks.append((time.time() - t0, data))
s.close()

payload = b"".join(d for _, d in chunks)
check("SSE status 200", status_line.startswith("HTTP/1.1 200"), status_line.strip())
check("SSE content-type", headers.get("content-type", "").startswith("text/event-stream"),
      headers.get("content-type", ""))
check("SSE uses chunked encoding", headers.get("transfer-encoding", "").lower() == "chunked",
      headers.get("transfer-encoding", ""))
check("SSE delivered all events",
      b"data: tick 0\n\n" in payload and b"data: tick 4\n\n" in payload and
      b"event: done\ndata: bye\n\n" in payload, payload[:80])
check("SSE events arrived incrementally",
      len(chunks) >= 3 and chunks[-1][0] - chunks[0][0] >= 0.2,
      f"{len(chunks)} chunks over {chunks[-1][0] - chunks[0][0]:.2f}s" if chunks else "no chunks")

# --- 用 curl 交叉驗證（若系統有 curl）---
if shutil.which("curl"):
    out = subprocess.run(
        ["curl", "-sN", "--max-time", "5", f"http://127.0.0.1:{PORT}/sse"],
        capture_output=True, text=True)
    check("curl receives SSE events",
          "data: tick 0" in out.stdout and "event: done" in out.stdout,
          out.stdout.replace("\n", "\\n")[:80])
else:
    print("SKIP curl cross-check: curl not found")

failed = results.count(False)
print(f"\n{len(results)} checks, {failed} failed")
sys.exit(1 if failed else 0)
