"""leanweb HTTP/1.1 功能測試（僅使用標準函式庫）。用法：python3 tests/test_http.py [port]"""
import socket
import sys

PORT = int(sys.argv[1]) if len(sys.argv) > 1 else 8080
results = []


def check(name, ok, detail=""):
    results.append(ok)
    print(("PASS" if ok else "FAIL"), name, detail)


def recv_all(sock, timeout=3.0):
    sock.settimeout(timeout)
    data = b""
    try:
        while True:
            chunk = sock.recv(65536)
            if not chunk:
                break
            data += chunk
    except (socket.timeout, ConnectionResetError):
        pass
    return data


def responses(raw):
    """把連續的 HTTP 回應切開（依 content-length）。"""
    out = []
    while raw:
        head, _, rest = raw.partition(b"\r\n\r\n")
        if not _:
            break
        length = 0
        for line in head.split(b"\r\n")[1:]:
            k, _, v = line.partition(b":")
            if k.strip().lower() == b"content-length":
                length = int(v.strip())
        out.append((head.decode(), rest[:length]))
        raw = rest[length:]
    return out


def request(payload, close_after=True):
    with socket.create_connection(("127.0.0.1", PORT)) as s:
        s.sendall(payload)
        return responses(recv_all(s))


# 1. 基本 GET
r = request(b"GET /hello/bob HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
check("GET /hello/:name", r and r[0][0].startswith("HTTP/1.1 200") and r[0][1] == b"hello, bob!", str(r[0][1]) if r else "")

# 2. 路徑參數的 URL 解碼
r = request(b"GET /hello/a%20b+c HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
check("path param percent-decoding", r and r[0][1] == b"hello, a b c!", str(r[0][1]) if r else "")

# 3. 查詢字串解碼
r = request(b"GET /search?q=lean%2Bweb+x HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
check("query string decoding", r and r[0][1] == b"q=lean+web x", str(r[0][1]) if r else "")

# 4. 404 與 405（405 應帶 Allow 標頭）
r = request(b"GET /missing HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
check("404 not found", r and r[0][0].startswith("HTTP/1.1 404"))
r = request(b"DELETE /hello/x HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
check("405 method not allowed + Allow", r and r[0][0].startswith("HTTP/1.1 405") and "allow: GET" in r[0][0])

# 5. 大型 POST 回聲（1 MB）
body = bytes(i % 251 for i in range(1_000_000))
req = (b"POST /echo HTTP/1.1\r\nHost: x\r\nContent-Length: %d\r\nConnection: close\r\n\r\n" % len(body)) + body
r = request(req)
check("1MB POST echo", r and r[0][1] == body, f"got {len(r[0][1]) if r else 0} bytes")

# 5b. chunked 請求（端到端）：兩個分段要正確合併後回聲
chunked = (b"POST /echo HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: chunked\r\n"
           b"Connection: close\r\n\r\n"
           b"5\r\nhello\r\n6\r\n world\r\n0\r\n\r\n")
r = request(chunked)
check("chunked request echo", r and r[0][1] == b"hello world", str(r[0][1]) if r else "")

# 6. keep-alive：同一連線送三個請求（pipelining）
pipe = b"".join(b"GET /hello/%d HTTP/1.1\r\nHost: x\r\n\r\n" % i for i in range(3))
pipe = pipe[:-len(b"\r\n\r\n")] + b"\r\nConnection: close\r\n\r\n"
r = request(pipe)
check("keep-alive pipelining (3 requests)",
      len(r) == 3 and [x[1] for x in r] == [b"hello, 0!", b"hello, 1!", b"hello, 2!"],
      f"{len(r)} responses")

# 7. 格式錯誤的請求行應回 400
r = request(b"GARBAGE\r\n\r\n")
check("malformed request line -> 400", r and r[0][0].startswith("HTTP/1.1 400"))

# 8. HTTP/1.0 預設關閉連線
with socket.create_connection(("127.0.0.1", PORT)) as s:
    s.sendall(b"GET /hello/v10 HTTP/1.0\r\n\r\n")
    data = recv_all(s)
check("HTTP/1.0 closes connection", data.startswith(b"HTTP/1.1 200") and b"connection: close" in data)

# 9. 首頁
r = request(b"GET / HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
check("GET / returns html", r and r[0][0].startswith("HTTP/1.1 200") and b"<title>leanweb" in r[0][1])

failed = results.count(False)
print(f"\n{len(results)} checks, {failed} failed")
sys.exit(1 if failed else 0)
