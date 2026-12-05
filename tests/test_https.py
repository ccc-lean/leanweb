"""經由 TLS 代理的 HTTPS 與 WSS 測試。用法：python3 tests/test_https.py <tls_port>"""
import asyncio
import ssl
import sys
import urllib.request

import websockets

PORT = int(sys.argv[1])
ctx = ssl.create_default_context()
ctx.check_hostname = False
ctx.verify_mode = ssl.CERT_NONE   # 自簽憑證測試用

ok = True
body = urllib.request.urlopen(f"https://127.0.0.1:{PORT}/hello/tls", context=ctx, timeout=5).read()
print("HTTPS GET:", body)
ok &= body == b"hello, tls!"


async def wss():
    async with websockets.connect(f"wss://127.0.0.1:{PORT}/ws", ssl=ctx) as ws:
        await ws.send("secure hello")
        return await ws.recv()

echo = asyncio.run(wss())
print("WSS echo:", echo)
ok &= echo == "secure hello"
print("PASS" if ok else "FAIL")
sys.exit(0 if ok else 1)
