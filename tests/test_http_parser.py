"""v1.1：HTTP 解析器的安全強化。每個案例送出原始位元組，檢查伺服器回應的狀態碼。
用法：python3 tests/test_http_parser.py <連接埠>（伺服器：demo <連接埠>，有 /echo 路由）"""
import socket
import sys

PORT = int(sys.argv[1])
results = []


def status_of(raw: bytes, half_close: bool = False) -> str:
    with socket.create_connection(("127.0.0.1", PORT), timeout=5) as s:
        s.sendall(raw)
        if half_close:
            # 讓伺服器看到 EOF，用來測「缺少結尾」這類不完整的主體
            s.shutdown(socket.SHUT_WR)
        s.settimeout(5)
        data = b""
        try:
            while b"\r\n" not in data:
                chunk = s.recv(4096)
                if not chunk:
                    break
                data += chunk
        except (socket.timeout, ConnectionResetError):
            pass
    line = data.split(b"\r\n")[0].decode(errors="replace")
    return line.split(" ")[1] if line.startswith("HTTP/") else "closed"


def case(name, raw, expect, half_close: bool = False):
    got = status_of(raw, half_close=half_close)
    ok = got == expect
    results.append(ok)
    print(("PASS" if ok else "FAIL"), f"{name}: expected {expect}, got {got}")


H = b"Host: x\r\n"
# --- 合法請求 ---
case("valid GET", b"GET /hello/a HTTP/1.1\r\n" + H + b"\r\n", "200")
case("valid HTTP/1.0 without Host", b"GET /hello/a HTTP/1.0\r\n\r\n", "200")
body = b"hello"
case("valid POST with Content-Length", b"POST /echo HTTP/1.1\r\n" + H +
     b"Content-Length: 5\r\n\r\n" + body, "200")
case("duplicate identical Content-Length allowed", b"POST /echo HTTP/1.1\r\n" + H +
     b"Content-Length: 5\r\nContent-Length: 5\r\n\r\n" + body, "200")
case("valid chunked request",
     b"POST /echo HTTP/1.1\r\n" + H + b"Transfer-Encoding: chunked\r\n\r\n"
     b"5\r\nhello\r\n6\r\n world\r\n0\r\n\r\n", "200")
case("chunked with extensions and trailers",
     b"POST /echo HTTP/1.1\r\n" + H + b"Transfer-Encoding: chunked\r\n\r\n"
     b"5;name=value\r\nhello\r\n0\r\nX-Trailer: ok\r\n\r\n", "200")
case("chunked uppercase hex",
     b"POST /echo HTTP/1.1\r\n" + H + b"Transfer-Encoding: chunked\r\n\r\n"
     b"A\r\n0123456789\r\n0\r\n\r\n", "200")
case("chunked keep-alive pipelining",
     b"POST /echo HTTP/1.1\r\n" + H + b"Transfer-Encoding: chunked\r\n\r\n"
     b"5\r\nhello\r\n0\r\n\r\n"
     b"GET /hello/after HTTP/1.1\r\n" + H + b"Connection: close\r\n\r\n", "200")

# --- chunked 的錯誤 ---
case("chunked invalid chunk size -> 400",
     b"POST /echo HTTP/1.1\r\n" + H + b"Transfer-Encoding: chunked\r\n\r\nZZ\r\nhello\r\n0\r\n\r\n", "400")
case("chunked missing CRLF after data -> 400",
     b"POST /echo HTTP/1.1\r\n" + H + b"Transfer-Encoding: chunked\r\n\r\n5\r\nhelloXX0\r\n\r\n", "400")
case("chunked missing terminating chunk -> 400",
     b"POST /echo HTTP/1.1\r\n" + H + b"Transfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n", "400", half_close=True)
case("chunked body over limit -> 413",
     b"POST /echo HTTP/1.1\r\n" + H + b"Transfer-Encoding: chunked\r\n\r\nA7D8C0\r\n", "413")
case("chunked in HTTP/1.0 rejected -> 400",
     b"POST /echo HTTP/1.0\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n", "400")

# --- request smuggling 相關 ---
case("Content-Length + Transfer-Encoding rejected",
     b"POST /echo HTTP/1.1\r\n" + H + b"Content-Length: 4\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n", "400")
case("unsupported Transfer-Encoding -> 501",
     b"POST /echo HTTP/1.1\r\n" + H + b"Transfer-Encoding: gzip\r\n\r\n", "501")
case("multiple Transfer-Encoding headers rejected",
     b"POST /echo HTTP/1.1\r\n" + H + b"Transfer-Encoding: chunked\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n", "400")
case("conflicting Content-Length rejected",
     b"POST /echo HTTP/1.1\r\n" + H + b"Content-Length: 5\r\nContent-Length: 6\r\n\r\nhello", "400")
case("Content-Length with sign rejected", b"POST /echo HTTP/1.1\r\n" + H + b"Content-Length: +5\r\n\r\nhello", "400")
case("Content-Length with trailing junk rejected", b"POST /echo HTTP/1.1\r\n" + H + b"Content-Length: 5x\r\n\r\nhello", "400")
case("body larger than limit -> 413",
     b"POST /echo HTTP/1.1\r\n" + H + b"Content-Length: 11000000\r\n\r\n", "413")

# --- 標頭格式 ---
case("bare LF inside head rejected", b"GET / HTTP/1.1\nHost: x\r\n\r\n", "400")
case("obsolete line folding rejected", b"GET / HTTP/1.1\r\n X-Folded: y\r\n\r\n", "400")
case("header without colon rejected", b"GET / HTTP/1.1\r\nBroken\r\n\r\n", "400")
case("whitespace before colon rejected", b"GET / HTTP/1.1\r\nHost : x\r\n\r\n", "400")
case("invalid header name char rejected", b"GET / HTTP/1.1\r\nHo st: x\r\n\r\n", "400")
case("control character in header value rejected", b"GET / HTTP/1.1\r\n" + H + b"X-A: a\x01b\r\n\r\n", "400")
case("duplicate Host rejected (HTTP/1.1)", b"GET / HTTP/1.1\r\nHost: x\r\nHost: y\r\n\r\n", "400")
case("missing Host rejected (HTTP/1.1)", b"GET / HTTP/1.1\r\n\r\n", "400")
case("too many headers -> 431", b"GET / HTTP/1.1\r\n" + H +
     b"".join(b"X-%d: v\r\n" % i for i in range(101)) + b"\r\n", "431")

# --- 請求行 ---
case("absolute-form target rejected", b"GET http://x/ HTTP/1.1\r\n" + H + b"\r\n", "400")
case("unsupported HTTP version -> 505", b"GET / HTTP/2.0\r\n" + H + b"\r\n", "505")
case("malformed request line rejected", b"GET / \r\n" + H + b"\r\n", "400")
case("invalid method token rejected", b"G(E)T / HTTP/1.1\r\n" + H + b"\r\n", "400")

failed = results.count(False)
print(f"\n{len(results)} checks, {failed} failed")
sys.exit(1 if failed else 0)
