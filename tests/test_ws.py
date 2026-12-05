"""leanweb WebSocket 功能測試（需要 pip install websockets）。
用法：python3 tests/test_ws.py [port]"""
import asyncio
import sys

import websockets

PORT = int(sys.argv[1]) if len(sys.argv) > 1 else 8080
URL = f"ws://127.0.0.1:{PORT}/ws"
results = []


def check(name, ok, detail=""):
    results.append(ok)
    print(("PASS" if ok else "FAIL"), name, detail)


async def main():
    # 1. 握手（websockets 會驗證 Sec-WebSocket-Accept）與文字回顯
    async with websockets.connect(URL) as ws:
        await ws.send("hello 世界")
        check("text echo", await ws.recv() == "hello 世界")

        # 2. 二進位回顯
        data = bytes(range(256))
        await ws.send(data)
        check("binary echo", await ws.recv() == data)

        # 3. 中等長度（16 位元長度欄位）
        mid = "x" * 1000
        await ws.send(mid)
        check("medium frame (126 len)", await ws.recv() == mid)

        # 4. 大型訊框（64 位元長度欄位，約 200 KB）
        big = b"\xab" * 200_000
        await ws.send(big)
        check("large frame (127 len, 200KB)", await ws.recv() == big)

        # 5. 多則訊息依序回覆
        for i in range(50):
            await ws.send(f"m{i}")
        got = [await ws.recv() for _ in range(50)]
        check("50 messages in order", got == [f"m{i}" for i in range(50)])

        # 6. ping/pong（客戶端送 ping，伺服器自動回 pong）
        pong = await ws.ping(b"pp")
        await asyncio.wait_for(pong, timeout=5)
        check("ping/pong", True)

    # 7. 正常關閉碼 1000
    async with websockets.connect(URL) as ws:
        await ws.close(code=1000)
        check("close handshake", True)

    # 8. 多連線同時運作
    async def client(i):
        async with websockets.connect(URL) as ws:
            await ws.send(f"c{i}")
            return await ws.recv() == f"c{i}"

    oks = await asyncio.gather(*(client(i) for i in range(20)))
    check("20 concurrent clients", all(oks), f"{sum(oks)}/20")

    # 9. 非 WebSocket 路徑應拒絕升級
    try:
        async with websockets.connect(f"ws://127.0.0.1:{PORT}/nope"):
            check("unknown ws path rejected", False)
    except Exception:
        check("unknown ws path rejected", True)

    failed = results.count(False)
    print(f"\n{len(results)} checks, {failed} failed")
    sys.exit(1 if failed else 0)


asyncio.run(main())
