"""v1.1：CORS 白名單與預檢請求。伺服器需為 webapp（允許來源 http://localhost:3000）。
用法：python3 tests/test_cors.py <連接埠>"""
import sys
import urllib.error
import urllib.request

PORT = sys.argv[1]
BASE = f"http://127.0.0.1:{PORT}"
ALLOWED = "http://localhost:3000"
results = []


def check(name, ok, detail=""):
    results.append(bool(ok))
    print(("PASS" if ok else "FAIL"), name, detail)


def req(method, path, headers):
    r = urllib.request.Request(BASE + path, method=method, headers=headers)
    try:
        with urllib.request.urlopen(r, timeout=5) as resp:
            return resp.status, {k.lower(): v for k, v in resp.headers.items()}
    except urllib.error.HTTPError as e:
        return e.code, {k.lower(): v for k, v in e.headers.items()}


st, h = req("GET", "/api/messages", {"Origin": ALLOWED})
check("simple GET from allowed origin gets ACAO",
      st == 200 and h.get("access-control-allow-origin") == ALLOWED, str(h.get("access-control-allow-origin")))
st, h = req("GET", "/api/messages", {})
check("GET without Origin gets no ACAO", st == 200 and "access-control-allow-origin" not in h)
st, h = req("GET", "/api/messages", {"Origin": "http://evil.example"})
check("GET from disallowed origin: no ACAO", st == 200 and "access-control-allow-origin" not in h)

st, h = req("OPTIONS", "/api/messages", {
    "Origin": ALLOWED, "Access-Control-Request-Method": "POST",
    "Access-Control-Request-Headers": "content-type"})
check("preflight from allowed origin -> 204 with methods/headers",
      st == 204 and h.get("access-control-allow-origin") == ALLOWED
      and "POST" in h.get("access-control-allow-methods", "")
      and h.get("access-control-allow-headers") == "content-type", str(st))
st, h = req("OPTIONS", "/api/messages", {
    "Origin": "http://evil.example", "Access-Control-Request-Method": "POST"})
check("preflight from disallowed origin -> 403", st == 403)
st, h = req("POST", "/api/messages", {"Origin": "http://evil.example", "Content-Type": "application/json"})
check("preflight-less POST still handled by routes (no ACAO for disallowed)", "access-control-allow-origin" not in h)

failed = results.count(False)
print(f"\n{len(results)} checks, {failed} failed")
sys.exit(1 if failed else 0)
