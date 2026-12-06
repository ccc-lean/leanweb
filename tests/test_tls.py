"""leanweb 原生 TLS（rustls）測試：HTTPS 與 WSS 使用真正的憑證驗證（不跳過），
並確認未信任的憑證會被拒絕。
用法：python3 tests/test_tls.py <https 連接埠> <ca.pem>"""
import asyncio
import ssl
import sys
import urllib.request

import websockets

port, ca = sys.argv[1], sys.argv[2]
base = f"https://127.0.0.1:{port}"
results = []


def check(name, ok, detail=""):
    results.append(bool(ok))
    print(("PASS" if ok else "FAIL"), name, detail)


ctx = ssl.create_default_context(cafile=ca)
body = urllib.request.urlopen(f"{base}/hello/tls", context=ctx, timeout=5).read()
check("HTTPS with verified certificate", body == b"hello, tls!", body)


async def wss():
    async with websockets.connect(f"wss://127.0.0.1:{port}/ws", ssl=ctx) as ws:
        out = []
        for i in range(10):
            await ws.send(f"m{i}")
            out.append(await ws.recv())
        return out == [f"m{i}" for i in range(10)]


check("WSS: 10 ordered messages", asyncio.run(wss()))

big = b"z" * 300_000
req = urllib.request.Request(f"{base}/echo", data=big, method="POST")
check("HTTPS large POST (300KB) echoed", urllib.request.urlopen(req, context=ctx, timeout=10).read() == big)

try:
    urllib.request.urlopen(f"{base}/hello/x", context=ssl.create_default_context(), timeout=5)
    check("untrusted certificate rejected", False)
except (urllib.error.URLError, ssl.SSLError):
    check("untrusted certificate rejected", True)

failed = results.count(False)
print(f"\n{len(results)} checks, {failed} failed")
sys.exit(1 if failed else 0)
