"""v1.2：留言列表的游標分頁。需要一台乾淨的 webapp（本測試會建立 210 則留言）。
用法：python3 tests/test_pagination.py <連接埠>"""
import json
import sys
import urllib.error
import urllib.request

PORT = sys.argv[1]
BASE = f"http://127.0.0.1:{PORT}"
N = 210
results = []


def check(name, ok, detail=""):
    results.append(bool(ok))
    print(("PASS" if ok else "FAIL"), name, detail)


def get_json(path):
    try:
        with urllib.request.urlopen(BASE + path, timeout=10) as r:
            return r.status, json.loads(r.read())
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read())


def post(text):
    req = urllib.request.Request(BASE + "/api/messages",
                                 data=json.dumps({"author": "pager", "text": text}).encode(),
                                 headers={"content-type": "application/json"}, method="POST")
    with urllib.request.urlopen(req, timeout=10) as r:
        return r.status


for i in range(N):
    post(f"m{i}")

st, page = get_json("/api/messages")
check("default limit is 50", st == 200 and len(page["items"]) == 50, str(len(page["items"])))
check("items are chronological (oldest first)",
      [m["id"] for m in page["items"]] == sorted(m["id"] for m in page["items"]))
check("newest page ends with the newest message", page["items"][-1]["id"] == N)
check("hasMore true and nextBefore is oldest id on page",
      page["hasMore"] is True and page["nextBefore"] == page["items"][0]["id"])

# 沿著游標走完全部留言：不重複、不遺漏、順序正確
collected = []
cursor = None
pages = 0
while True:
    path = "/api/messages?limit=50" + (f"&before={cursor}" if cursor is not None else "")
    st, p = get_json(path)
    pages += 1
    collected = p["items"] + collected
    if not p["hasMore"]:
        check("last page has hasMore=false and nextBefore=null", p["nextBefore"] is None)
        break
    cursor = p["nextBefore"]
    if pages > 20:
        break
ids = [m["id"] for m in collected]
check(f"cursor walk returns all {N} messages once, in order",
      ids == list(range(1, N + 1)), f"{len(ids)} messages in {pages} pages")

st, p = get_json("/api/messages?limit=500")
check("limit above 200 is clamped to 200", st == 200 and len(p["items"]) == 200, str(len(p["items"])))

st, p = get_json("/api/messages?limit=0")
check("limit=0 rejected (422)", st == 422 and "error" in p)
st, p = get_json("/api/messages?limit=abc")
check("non-numeric limit rejected (422)", st == 422)
st, p = get_json("/api/messages?before=xyz")
check("non-numeric before rejected (422)", st == 422)
st, p = get_json("/api/messages?before=1")
check("before=1 returns empty page with no more", st == 200 and p["items"] == [] and p["hasMore"] is False)

failed = results.count(False)
print(f"\n{len(results)} checks, {failed} failed")
sys.exit(1 if failed else 0)
