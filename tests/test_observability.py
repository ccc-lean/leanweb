"""v1.3：結構化日誌、request id、Prometheus 指標與持久化留言儲存。
由本腳本自行啟動 webapp（才能控制環境變數與重啟）。
用法：python3 tests/test_observability.py <webapp 執行檔> <連接埠>"""
import http.client
import json
import os
import re
import signal
import socket
import subprocess
import sys
import tempfile
import time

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


def stop(proc):
    proc.send_signal(signal.SIGTERM)
    try:
        rc = proc.wait(timeout=10)
    except subprocess.TimeoutExpired:
        proc.kill()
        rc = None
    out = proc.stdout.read().decode(errors="replace") if proc.stdout else ""
    return rc, out


def request(method, path, body=None, headers=None):
    conn = http.client.HTTPConnection("127.0.0.1", PORT, timeout=5)
    data = None
    hdrs = dict(headers or {})
    if body is not None:
        data = json.dumps(body).encode()
        hdrs.setdefault("content-type", "application/json")
    conn.request(method, path, body=data, headers=hdrs)
    resp = conn.getresponse()
    text = resp.read().decode()
    result = (resp.status, {k.lower(): v for k, v in resp.getheaders()}, text)
    conn.close()
    return result


def json_logs(out):
    lines = []
    for line in out.splitlines():
        line = line.strip()
        if line.startswith("{"):
            try:
                lines.append(json.loads(line))
            except json.JSONDecodeError:
                pass
    return lines


def metric(text, name):
    m = re.search(rf"^{re.escape(name)} ([0-9eE+.\-]+)$", text, re.MULTILINE)
    return float(m.group(1)) if m else None


def metric_labeled(text, name, labels):
    pat = rf"^{re.escape(name)}\{{{labels}\}} ([0-9eE+.\-]+)$"
    m = re.search(pat, text, re.MULTILINE)
    return float(m.group(1)) if m else None


path = os.path.join(tempfile.mkdtemp(prefix="leanweb-obs-"), "messages.jsonl")
env = {"LEANWEB_MESSAGES_FILE": path}

proc = start(env)
try:
    st, hdrs, body = request("POST", "/api/messages", {"author": "alice", "text": "hello"},
                             {"x-request-id": "test-abc"})
    check("POST with client request id -> 201", st == 201, str(st))
    check("response echoes x-request-id", hdrs.get("x-request-id") == "test-abc", hdrs.get("x-request-id", ""))

    st, hdrs, _ = request("POST", "/api/messages", {"author": "bob", "text": "second"})
    rid = hdrs.get("x-request-id", "")
    check("generated request id is 32 hex chars",
          st == 201 and re.fullmatch(r"[0-9a-f]{32}", rid) is not None, rid)

    st, _, body = request("GET", "/api/messages")
    items = json.loads(body)["items"]
    check("messages are served after write", st == 200 and [m["text"] for m in items] == ["hello", "second"],
          str(items))

    st, hdrs, text = request("GET", "/metrics")
    check("/metrics content-type is prometheus text",
          st == 200 and hdrs.get("content-type", "").startswith("text/plain"), hdrs.get("content-type", ""))
    total = metric(text, "leanweb_requests_total")
    count = metric(text, "leanweb_request_duration_seconds_count")
    ok_201 = metric_labeled(text, "leanweb_responses_total", 'status="201"')
    ok_200 = metric_labeled(text, "leanweb_responses_total", 'status="200"')
    check("metrics count requests", total is not None and total >= 3, str(total))
    check("metrics status distribution", (ok_201 or 0) >= 2 and (ok_200 or 0) >= 1, f"201={ok_201} 200={ok_200}")
    check("metrics histogram count matches total", count == total, f"count={count} total={total}")
    check("metrics has +Inf bucket", 'leanweb_request_duration_seconds_bucket{le="+Inf"}' in text)
    check("metrics active connections gauge", metric(text, "leanweb_active_connections") is not None)
    check("metrics websocket clients gauge", metric(text, "leanweb_websocket_clients") == 0)

    rc, out = stop(proc)
    proc = None
    check("server stops cleanly", rc == 0, f"rc={rc}")
    logs = json_logs(out)
    hit = next((l for l in logs if l.get("request_id") == "test-abc"), None)
    check("structured log line has request fields",
          hit is not None and hit.get("method") == "POST" and hit.get("path") == "/api/messages"
          and hit.get("status") == 201 and isinstance(hit.get("duration_ms"), (int, float)), str(hit))
    check("all log lines are valid JSON", len(logs) >= 4, f"{len(logs)} json lines")

    with open(path, "r", encoding="utf-8") as f:
        stored = f.read().splitlines()
    check("messages persisted as JSON lines", len(stored) == 2 and json.loads(stored[0])["text"] == "hello",
          str(stored))
finally:
    if proc is not None and proc.poll() is None:
        proc.kill()

# 重新啟動：資料應還原；壞掉的行應被忽略且不影響後續寫入
with open(path, "a", encoding="utf-8") as f:
    f.write("this is not json\n")

proc = start(env)
try:
    st, _, body = request("GET", "/api/messages")
    items = json.loads(body)["items"]
    check("messages restored after restart", st == 200 and [m["id"] for m in items] == [1, 2], str(items))

    st, _, body = request("POST", "/api/messages", {"author": "carol", "text": "third"})
    check("id continues after restart", st == 201 and json.loads(body)["id"] == 3, body)

    rc, out = stop(proc)
    proc = None
    check("restart tolerates corrupt line", rc == 0 and "ignoring" in out, out.strip().splitlines()[:2])
finally:
    if proc is not None and proc.poll() is None:
        proc.kill()

failed = results.count(False)
print(f"\n{len(results)} checks, {failed} failed")
sys.exit(1 if failed else 0)
