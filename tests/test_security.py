"""v1.5：限流（per-IP token bucket）、可信代理與安全標頭。
由本腳本自行啟動多個 webapp 實例（不同環境變數）。
用法：python3 tests/test_security.py <webapp 執行檔> <連接埠>"""
import json
import os
import signal
import socket
import subprocess
import sys
import time
import urllib.error
import urllib.request

BIN, PORT = sys.argv[1], int(sys.argv[2])
results = []


def check(name, ok, detail=""):
    results.append(bool(ok))
    print(("PASS" if ok else "FAIL"), name, detail)


def wait_port(port, limit=15):
    end = time.time() + limit
    while time.time() < end:
        try:
            socket.create_connection(("127.0.0.1", port), timeout=0.5).close()
            return True
        except OSError:
            time.sleep(0.1)
    return False


def start(env_extra):
    env = dict(os.environ, **env_extra)
    proc = subprocess.Popen([BIN, str(PORT)], env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    if not wait_port(PORT):
        proc.kill()
        raise SystemExit(f"server did not start on port {PORT}")
    return proc


def get(path, headers=None):
    req = urllib.request.Request(f"http://127.0.0.1:{PORT}{path}", headers=headers or {})
    try:
        with urllib.request.urlopen(req, timeout=5) as r:
            return r.status, dict(r.headers), r.read()
    except urllib.error.HTTPError as e:
        return e.code, dict(e.headers), e.read()


def stop(proc):
    proc.send_signal(signal.SIGTERM)
    try:
        proc.wait(timeout=10)
    except subprocess.TimeoutExpired:
        proc.kill()
    out = proc.stdout.read().decode(errors="replace") if proc.stdout else ""
    return out


# --- 實例 A：預設（無限流、無可信代理）---
proc = start({})
try:
    st, hs, body = get("/api/health")
    check("nosniff header set", hs.get("x-content-type-options") == "nosniff", str(hs.get("x-content-type-options")))
    check("hsts not set by default", "strict-transport-security" not in hs)
    check("csp not set by default", "content-security-policy" not in hs)
    obj = json.loads(body)
    check("client_ip is peer when untrusted", obj.get("client_ip") == "127.0.0.1", str(obj))
    check("scheme is http by default", obj.get("scheme") == "http")
    st, _, body = get("/api/health", {"x-forwarded-for": "9.9.9.9"})
    check("XFF ignored when proxy untrusted", json.loads(body).get("client_ip") == "127.0.0.1", body.decode())
    st, _, body = get("/api/health", {"x-forwarded-proto": "https"})
    check("XFP ignored when proxy untrusted", json.loads(body).get("scheme") == "http", body.decode())
finally:
    out_a = stop(proc)

# --- 實例 B：限流 5,1 + 信任 127.0.0.1 ---
proc = start({"LEANWEB_RATE_LIMIT": "5,1", "LEANWEB_TRUSTED_PROXIES": "127.0.0.1"})
try:
    st, hs, body = get("/api/health", {"x-forwarded-for": "9.9.9.9"})
    check("trusted proxy: XFF becomes client_ip", json.loads(body).get("client_ip") == "9.9.9.9", body.decode())
    st, _, body = get("/api/health", {"x-forwarded-proto": "https", "x-forwarded-for": "9.9.9.9"})
    check("trusted proxy: XFP becomes scheme", json.loads(body).get("scheme") == "https", body.decode())

    # 以 XFF=9.9.9.9 為鍵消耗 token：此實例已用掉 2 個，再打 4 次應出現 429
    codes = []
    for _ in range(4):
        st, _, _ = get("/api/health", {"x-forwarded-for": "9.9.9.9"})
        codes.append(st)
    check("burst hits 429", 429 in codes, str(codes))
    st, hs, body = get("/api/health", {"x-forwarded-for": "9.9.9.9"})
    e = json.loads(body)["error"]
    check("429 unified error with retry-after",
          st == 429 and e.get("code") == "rate_limited" and 1 <= int(hs.get("retry-after", "0")) <= 10,
          f"{st} {hs.get('retry-after')}")

    # 換一個 XFF（另一個 bucket）應該立刻可用
    st, _, _ = get("/api/health", {"x-forwarded-for": "8.8.8.8"})
    check("different XFF has its own bucket", st == 200, str(st))

    # 等待回填（refill 1/s），應該再次放行
    time.sleep(2.2)
    st, _, _ = get("/api/health", {"x-forwarded-for": "9.9.9.9"})
    check("bucket refills over time", st == 200, str(st))
finally:
    stop(proc)

# --- 實例 C：HSTS/CSP + 無效的可信代理設定 ---
proc = start({"LEANWEB_HSTS_MAX_AGE": "31536000",
              "LEANWEB_CSP": "default-src 'self'",
              "LEANWEB_TRUSTED_PROXIES": "not-an-ip"})
try:
    st, hs, _ = get("/api/health")
    check("hsts header when configured", hs.get("strict-transport-security") == "max-age=31536000",
          str(hs.get("strict-transport-security")))
    check("csp header when configured", hs.get("content-security-policy") == "default-src 'self'",
          str(hs.get("content-security-policy")))
finally:
    out_c = stop(proc)

check("invalid trusted proxies warning logged", "ignoring" in out_c and "TRUSTED_PROXIES" in out_c,
      out_c.strip().splitlines()[:2])

failed = results.count(False)
print(f"\n{len(results)} checks, {failed} failed")
sys.exit(1 if failed else 0)
