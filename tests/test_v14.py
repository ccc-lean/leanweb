"""v1.4：路由群組、型別化參數、統一錯誤格式與 OpenAPI。
用法：python3 tests/test_v14.py <連接埠>（伺服器需先以 webapp 啟動，並設定 LEANWEB_SESSION_SECRET）"""
import json
import sys
import urllib.error
import urllib.request

PORT = sys.argv[1]
BASE = f"http://127.0.0.1:{PORT}"
results = []


def check(name, ok, detail=""):
    results.append(bool(ok))
    print(("PASS" if ok else "FAIL"), name, detail)


def get(path, headers=None):
    req = urllib.request.Request(BASE + path, headers=headers or {})
    try:
        with urllib.request.urlopen(req, timeout=5) as r:
            return r.status, dict(r.headers), r.read()
    except urllib.error.HTTPError as e:
        return e.code, dict(e.headers), e.read()


def err(body):
    try:
        return json.loads(body).get("error", {})
    except (json.JSONDecodeError, AttributeError):
        return {}


# --- 統一錯誤格式：404 / 405 ---
st, hs, body = get("/api/definitely-missing")
e = err(body)
check("404 unified error JSON", st == 404 and e.get("code") == "not_found"
      and e.get("message") == "Not Found", body[:80].decode(errors="replace"))
check("404 carries request_id", isinstance(e.get("request_id"), str) and len(e["request_id"]) == 32)
check("404 has x-request-id header", len(hs.get("x-request-id", "")) == 32)
check("404 request_id matches header", hs.get("x-request-id") == e.get("request_id"))

req = urllib.request.Request(BASE + "/api/messages", data=b"", method="PUT")
try:
    with urllib.request.urlopen(req, timeout=5) as r:
        st, hs, body = r.status, dict(r.headers), r.read()
except urllib.error.HTTPError as ex:
    st, hs, body = ex.code, dict(ex.headers), ex.read()
e = err(body)
check("405 unified error + allow", st == 405 and e.get("code") == "method_not_allowed"
      and hs.get("allow", "").startswith("GET"), str(hs.get("allow")))

# --- 型別化查詢參數：錯誤自動 422 ---
st, _, body = get("/api/messages?limit=abc")
e = err(body)
check("limit=abc -> 422 invalid_query", st == 422 and e.get("code") == "invalid_query", body[:100].decode(errors="replace"))
st, _, body = get("/api/messages?limit=0")
check("limit=0 -> 422", st == 422 and err(body).get("code") == "invalid_query")
st, _, body = get("/api/messages?before=xyz")
check("before=xyz -> 422 invalid_query", st == 422 and "before" in err(body).get("message", ""))
st, _, body = get("/api/messages?limit=5")
check("limit=5 works", st == 200 and json.loads(body)["items"] is not None)

# --- 500：未捕捉的例外變成統一錯誤 ---
st, hs, body = get("/api/boom")
e = err(body)
check("handler exception -> 500 internal_error", st == 500 and e.get("code") == "internal_error", body[:80].decode(errors="replace"))

# --- OpenAPI ---
st, hs, body = get("/openapi.json")
spec = json.loads(body)
check("/openapi.json is OpenAPI 3.0.3", st == 200 and spec.get("openapi") == "3.0.3", str(spec.get("openapi")))
check("info title/version", spec.get("info", {}).get("title") == "leanweb guestbook"
      and spec.get("info", {}).get("version") == "1.4.0")
paths = spec.get("paths", {})
check("messages GET documented", "get" in paths.get("/api/messages", {}))
get_op = paths.get("/api/messages", {}).get("get", {})
params = {p["name"]: p for p in get_op.get("parameters", [])}
check("query params documented", "limit" in params and "before" in params
      and params["limit"].get("in") == "query" and params["limit"].get("required") is False,
      str(sorted(params)))
post_op = paths.get("/api/messages", {}).get("post", {})
rb = post_op.get("requestBody", {}).get("content", {}).get("application/json", {}).get("schema", {})
check("POST requestBody schema", rb.get("type") == "object" and "author" in rb.get("properties", {}), str(rb)[:100])
check("POST response codes", {r for r in post_op.get("responses", {})} >= {"201", "422"},
      str(sorted(post_op.get("responses", {}))))
check("unmatched routes get default docs", "get" in paths.get("/api/health", {}))

st, hs, body = get("/docs")
html = body.decode(errors="replace")
check("/docs is Swagger UI page", st == 200 and "swagger-ui" in html and "/openapi.json" in html)

# --- 路由群組：中介層只套用到群組內的路由 ---
# /api/boom 在群組內但 GET 不經過 CSRF；/api/session/protected（POST）會被 CSRF 擋下（在 test_session.py 驗證）
st, _, _ = get("/api/boom")
check("group route reachable without csrf on GET", st == 500)  # boom 一定丟例外，500 代表路由已註冊且中介層放行

failed = results.count(False)
print(f"\n{len(results)} checks, {failed} failed")
sys.exit(1 if failed else 0)
