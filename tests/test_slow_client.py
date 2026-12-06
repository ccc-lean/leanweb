"""v1.1：慢客戶端不得拖住其他客戶端。
一個 WebSocket 客戶端完全不讀取；另一個正常客戶端必須在時限內收到全部廣播（依序）；
慢客戶端的輸出佇列滿後應被斷開（health 的 clients 數減少）。
用法：python3 tests/test_slow_client.py <連接埠>（伺服器：webapp <連接埠>）"""
import asyncio
import json
import sys
import time
import urllib.request

import websockets

PORT = sys.argv[1]
BASE = f"http://127.0.0.1:{PORT}"
WS = f"ws://127.0.0.1:{PORT}/ws"
N = 15000  # 需超過 TCP 核心緩衝（數 MB），慢客戶端才會真的積壓
results = []


def check(name, ok, detail=""):
    results.append(bool(ok))
    print(("PASS" if ok else "FAIL"), name, detail)


def health():
    with urllib.request.urlopen(BASE + "/api/health", timeout=5) as r:
        return json.loads(r.read())


def post(text):
    req = urllib.request.Request(BASE + "/api/messages",
                                 data=json.dumps({"author": "load", "text": text}).encode(),
                                 headers={"content-type": "application/json"}, method="POST")
    with urllib.request.urlopen(req, timeout=5) as r:
        return r.status


async def main():
    async with websockets.connect(WS, max_size=None) as fast:
        await fast.recv()  # hello
        slow = await websockets.connect(WS, max_size=None)  # 永不讀取
        check("both clients connected", health().get("clients") == 2, str(health()))

        payload = "x" * 400  # 留言內容上限為 500 字元
        got = []

        async def reader():
            # 快客戶端必須「邊發送邊讀取」，這才是正常客戶端的行為
            while len(got) < N:
                ev = json.loads(await asyncio.wait_for(fast.recv(), 60))
                if ev.get("type") == "message":
                    got.append(ev["message"]["text"].split(":")[0])

        t0 = time.time()
        reader_task = asyncio.create_task(reader())
        await asyncio.to_thread(lambda: [post(f"{i}:{payload}") for i in range(N)])
        post_secs = time.time() - t0
        try:
            await asyncio.wait_for(reader_task, 120)
        except Exception as e:
            print("reader stopped:", type(e).__name__, e)
        check(f"fast client received all {N} broadcasts in order",
              got == [str(i) for i in range(N)], f"got {len(got)} (posts took {post_secs:.1f}s)")

        await asyncio.sleep(0.5)
        check("slow client disconnected (outbox full)", health().get("clients") == 1, str(health()))
        try:
            await asyncio.wait_for(slow.close(), 5)
        except Exception:
            pass

    failed = results.count(False)
    print(f"\n{len(results)} checks, {failed} failed")
    sys.exit(1 if failed else 0)


asyncio.run(main())
