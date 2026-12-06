"""v1.4：簽章 cookie session 與 CSRF 保護。
用法：python3 tests/test_session.py <連接埠>（伺服器需以 webapp 啟動，LEANWEB_SESSION_SECRET 為已知值）"""
import base64
import hashlib
import hmac
import json
import sys
import time
import urllib.error
import urllib.request

PORT = sys.argv[1]
BASE = f"http://127.0.0.1:{PORT}"
SECRET = bytes.fromhex("00112233445566778899aabbccddeeff")
results = []


def check(name, ok, detail=""):
    results.append(bool(ok))
    print(("PASS" if ok else "FAIL"), name, detail)


def request(method, path, data=None, headers=None):
    req = urllib.request.Request(BASE + path, data=data, headers=headers or {}, method=method)
    try:
        with urllib.request.urlopen(req, timeout=5) as r:
            return r.status, dict(r.headers), r.read()
    except urllib.error.HTTPError as e:
        return e.code, dict(e.headers), e.read()


def make_cookie(payload_b64, sig_b64):
    return f"leanweb_session={payload_b64}.{sig_b64}"


def sign(payload_b64: str) -> str:
    # leanweb 對 base64 字串本身（而非解碼後的 payload）做 HMAC
    return base64.urlsafe_b64encode(hmac.new(SECRET, payload_b64.encode(), hashlib.sha256).digest()).decode().rstrip("=")


# 1. 取得 session：Set-Cookie 屬性與 csrf token
st, hs, body = request("GET", "/api/session")
set_cookie = hs.get("set-cookie", "")
check("GET /api/session -> 200 with csrf_token", st == 200 and "csrf_token" in json.loads(body), body[:80].decode())
check("cookie has HttpOnly", "HttpOnly" in set_cookie, set_cookie[:60])
check("cookie has SameSite=Lax", "SameSite=Lax" in set_cookie)
check("cookie has Path=/", "Path=/" in set_cookie)
value = set_cookie.split("leanweb_session=")[1].split(";")[0]
payload_b64, sig_b64 = value.rsplit(".", 1)
expected_sig = sign(payload_b64)
check("cookie signature is valid HMAC-SHA256", sig_b64 == expected_sig, f"{sig_b64[:12]}... vs {expected_sig[:12]}...")
csrf = json.loads(body)["csrf_token"]

# 2. CSRF：無 session、無 token、正確 token、偽造 token
st, _, body = request("POST", "/api/session/protected")
check("POST without session -> 403 csrf_missing_session",
      st == 403 and json.loads(body)["error"]["code"] == "csrf_missing_session", body[:80].decode())

st, _, body = request("POST", "/api/session/protected",
                      headers={"cookie": make_cookie(payload_b64, sig_b64)})
check("POST with session but no token -> 403 csrf_missing",
      st == 403 and json.loads(body)["error"]["code"] == "csrf_missing", body[:80].decode())

st, _, body = request("POST", "/api/session/protected",
                      headers={"cookie": make_cookie(payload_b64, sig_b64), "x-csrf-token": "wrong"})
check("POST with wrong token -> 403 csrf_invalid",
      st == 403 and json.loads(body)["error"]["code"] == "csrf_invalid", body[:80].decode())

st, _, body = request("POST", "/api/session/protected",
                      headers={"cookie": make_cookie(payload_b64, sig_b64), "x-csrf-token": csrf})
check("POST with correct token -> 200", st == 200 and json.loads(body).get("ok") is True, body[:80].decode())

# 3. 簽章不符的 cookie（改一個位元組）-> 403
tampered = payload_b64[:-2] + ("AA" if not payload_b64.endswith("AA") else "BB")
st, _, body = request("POST", "/api/session/protected",
                      headers={"cookie": make_cookie(tampered, sig_b64), "x-csrf-token": csrf})
check("tampered cookie -> 403 csrf_missing_session",
      st == 403 and json.loads(body)["error"]["code"] == "csrf_missing_session", body[:80].decode())

# 4. 用同一把 secret 偽造「已過期」的 session -> 403
expired_payload = json.dumps({"user": "attacker", "_csrf": csrf, "_exp": int(time.time()) - 10},
                             separators=(",", ":")).encode()
expired_b64 = base64.urlsafe_b64encode(expired_payload).decode().rstrip("=")
st, _, body = request("POST", "/api/session/protected",
                      headers={"cookie": make_cookie(expired_b64, sign(expired_b64)), "x-csrf-token": csrf})
check("expired (but correctly signed) cookie -> 403",
      st == 403 and json.loads(body)["error"]["code"] == "csrf_missing_session", body[:80].decode())

# 5. 亂寫的 cookie 值 -> 403（不會 500）
st, _, body = request("GET", "/api/session/protected", headers={"cookie": "leanweb_session=garbage"})
check("garbage cookie does not crash (GET passes, 405 on POST path)", st in (200, 403, 405), str(st))
st, _, body = request("POST", "/api/session/protected", headers={"cookie": "leanweb_session=garbage"})
check("garbage cookie on POST -> 403", st == 403, str(st))

failed = results.count(False)
print(f"\n{len(results)} checks, {failed} failed")
sys.exit(1 if failed else 0)
