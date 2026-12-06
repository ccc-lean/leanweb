"""留言板範例的整合測試：靜態檔案、REST（fetch 用的 JSON）、HTML 表單、WebSocket 廣播與聊天。
用法：python3 tests/test_webapp.py <連接埠>（伺服器需先以 .lake/build/bin/webapp <連接埠> 啟動）"""
import asyncio
import json
import socket
import sys
import time
import urllib.error
import urllib.request

import websockets

PORT = sys.argv[1]
BASE = f"http://127.0.0.1:{PORT}"
WS = f"ws://127.0.0.1:{PORT}/ws"
results = []


def check(name, ok, detail=""):
    results.append(bool(ok))
    print(("PASS" if ok else "FAIL"), name, detail)


def get(path):
    with urllib.request.urlopen(BASE + path, timeout=5) as r:
        return r.status, r.headers.get("content-type", ""), r.read()


def post_json(path, obj):
    req = urllib.request.Request(BASE + path, data=json.dumps(obj).encode(),
                                 headers={"content-type": "application/json"}, method="POST")
    try:
        with urllib.request.urlopen(req, timeout=5) as r:
            return r.status, json.loads(r.read())
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read())


def raw_status(request_bytes):
    with socket.create_connection(("127.0.0.1", int(PORT))) as s:
        s.sendall(request_bytes)
        return s.recv(200).split(b"\r\n")[0].decode()


async def main():
    # --- 靜態檔案 ---
    st, ct, body = get("/")
    check("index.html served", st == 200 and ct.startswith("text/html") and "留言板".encode() in body)
    st, ct, _ = get("/static/app.js")
    check("app.js content-type", st == 200 and ct.startswith("text/javascript"))
    st, ct, _ = get("/static/style.css")
    check("style.css content-type", st == 200 and ct.startswith("text/css"))
    try:
        get("/static/missing.js")
        check("missing file -> 404", False)
    except urllib.error.HTTPError as e:
        check("missing file -> 404", e.code == 404)
    check("path traversal rejected (403)",
          raw_status(b"GET /static/%2e%2e/%2e%2e/etc/passwd HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n").startswith("HTTP/1.1 403"))

    # --- REST（fetch 使用的 JSON API）---
    st, obj = post_json("/api/messages", {"author": "tester", "text": "rest hello"})
    check("POST /api/messages -> 201 with id", st == 201 and isinstance(obj.get("id"), int), str(obj))
    st, obj = post_json("/api/messages", {"author": "", "text": "x"})
    check("invalid JSON input -> 422", st == 422 and "error" in obj)
    st, obj = post_json("/api/messages", {"author": "a"})
    check("missing field -> 422", st == 422)
    st, ct, body = get("/api/messages")
    msgs = json.loads(body)["items"]
    check("GET /api/messages lists stored message",
          any(m["text"] == "rest hello" and m["author"] == "tester" for m in msgs))

    # --- HTML 表單（urlencoded，PRG）---
    req = urllib.request.Request(BASE + "/guestbook", data=b"author=form+user&text=hi%20there%21",
                                 headers={"content-type": "application/x-www-form-urlencoded"}, method="POST")

    class NoRedirect(urllib.request.HTTPRedirectHandler):
        def redirect_request(self, *a, **k):
            return None
    opener = urllib.request.build_opener(NoRedirect)
    try:
        opener.open(req, timeout=5)
        check("form POST redirects (303)", False)
    except urllib.error.HTTPError as e:
        check("form POST redirects (303) to /#guestbook", e.code == 303 and e.headers.get("location") == "/#guestbook")
    st, ct, body = get("/api/messages")
    check("form submission stored with decoded fields",
          any(m["author"] == "form user" and m["text"] == "hi there!" for m in json.loads(body)["items"]))

    # --- WebSocket：hello、HTTP 寫入的廣播、聊天、客戶端計數 ---
    async with websockets.connect(WS) as a:
        hello = json.loads(await a.recv())
        check("ws hello event", hello.get("type") == "hello" and hello.get("clients", 0) >= 1, str(hello))
        async with websockets.connect(WS) as b:
            await b.recv()  # b 的 hello
            _, _, raw = get_health()
            check("health reports 2 clients", json.loads(raw).get("clients") == 2, raw.decode())

            # HTTP 寫入 -> 所有 WebSocket 客戶端都收到推播
            post_json("/api/messages", {"author": "http", "text": "broadcast me"})
            ev_a = json.loads(await asyncio.wait_for(a.recv(), 5))
            ev_b = json.loads(await asyncio.wait_for(b.recv(), 5))
            check("REST write broadcast to both websockets",
                  ev_a.get("type") == "message" and ev_b["message"]["text"] == "broadcast me")

            # WebSocket 聊天 -> 存入列表並推播給其他客戶端
            await b.send(json.dumps({"author": "bee", "text": "over websocket"}))
            ev = json.loads(await asyncio.wait_for(a.recv(), 5))
            check("ws chat message broadcast", ev["message"]["text"] == "over websocket" and ev["message"]["author"] == "bee")
            st, ct, body = get("/api/messages")
            check("ws chat message persisted", any(m["text"] == "over websocket" for m in json.loads(body)["items"]))

            # 無效的 ws 訊息回 error 事件
            # 廣播會包含發送者自己，因此讀到 error 事件為止
            await b.send("not json")
            err = None
            for _ in range(5):
                ev_b2 = json.loads(await asyncio.wait_for(b.recv(), 5))
                if ev_b2.get("type") == "error":
                    err = ev_b2
                    break
            check("invalid ws payload -> error event", err is not None and err.get("type") == "error")
    time.sleep(0.5)
    st, _, body = get("/api/health")
    check("clients removed after disconnect", json.loads(body).get("clients") == 0)

    failed = results.count(False)
    print(f"\n{len(results)} checks, {failed} failed")
    sys.exit(1 if failed else 0)


def get_health():
    return get("/api/health")


asyncio.run(main())
