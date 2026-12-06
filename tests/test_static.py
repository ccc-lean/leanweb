"""v1.2：靜態檔案的 ETag / 304 / Range。
用法：python3 tests/test_static.py <連接埠>
（伺服器：webapp <連接埠> <公開目錄>，其中包含 small.txt 與 1 MiB 的 big.bin）"""
import http.client
import sys

PORT = int(sys.argv[1])
results = []


def check(name, ok, detail=""):
    results.append(bool(ok))
    print(("PASS" if ok else "FAIL"), name, detail)


def get(path, headers=None):
    c = http.client.HTTPConnection("127.0.0.1", PORT, timeout=10)
    c.request("GET", path, headers=headers or {})
    r = c.getresponse()
    body = r.read()
    hs = {k.lower(): v for k, v in r.getheaders()}
    status = r.status
    c.close()
    return status, hs, body


SMALL = b"hello etag"
BIG = bytes(i % 256 for i in range(1024 * 1024))

# --- 基本與 ETag / 304 ---
st, hs, body = get("/static/small.txt")
check("small.txt served", st == 200 and body == SMALL, f"{st} {len(body)}B")
etag = hs.get("etag", "")
check("ETag header present and quoted", bool(etag) and etag.startswith('"') and etag.endswith('"'), etag)
check("Accept-Ranges advertised", hs.get("accept-ranges") == "bytes", hs.get("accept-ranges", ""))

st, hs2, body2 = get("/static/small.txt", {"If-None-Match": etag})
check("If-None-Match -> 304 with empty body", st == 304 and body2 == b"", f"{st} {len(body2)}B")
check("304 keeps ETag", hs2.get("etag") == etag, hs2.get("etag", ""))

st, _, _ = get("/static/small.txt", {"If-None-Match": "*"})
check("If-None-Match: * -> 304", st == 304, st)

st, _, _ = get("/static/small.txt", {"If-None-Match": '"nope"'})
check("non-matching If-None-Match -> 200", st == 200, st)

# --- Range / 206 ---
st, hs, body = get("/static/small.txt", {"Range": "bytes=0-4"})
check("Range 0-4 -> 206 hello", st == 206 and body == b"hello", f"{st} {body!r}")
check("Content-Range 0-4", hs.get("content-range") == "bytes 0-4/10", hs.get("content-range", ""))
check("206 Content-Length", hs.get("content-length") == "5", hs.get("content-length", ""))

st, hs, body = get("/static/small.txt", {"Range": "bytes=6-"})
check("open-ended Range -> 206", st == 206 and body == b"etag", f"{st} {body!r}")

st, hs, body = get("/static/small.txt", {"Range": "bytes=-5"})
check("suffix Range -> 206", st == 206 and body == b" etag", f"{st} {body!r}")

st, hs, body = get("/static/small.txt", {"Range": "bytes=0-999"})
check("end past EOF is clamped", st == 206 and body == SMALL, f"{st} {body!r}")
check("Content-Range clamped", hs.get("content-range") == "bytes 0-9/10", hs.get("content-range", ""))

st, hs, _ = get("/static/small.txt", {"Range": "bytes=10-"})
check("start at EOF -> 416", st == 416, st)
check("416 Content-Range */size", hs.get("content-range") == "bytes */10", hs.get("content-range", ""))

st, _, body = get("/static/small.txt", {"Range": "bytes=abc"})
check("malformed Range ignored -> 200 full", st == 200 and body == SMALL, f"{st} {body!r}")

st, _, body = get("/static/small.txt", {"Range": "bytes=0-1,3-4"})
check("multiple ranges ignored -> 200 full", st == 200 and body == SMALL, f"{st} {body!r}")

# --- 大檔案 ---
st, hs, body = get("/static/big.bin")
big_etag = hs.get("etag", "")
check("1 MiB file served", st == 200 and len(body) == len(BIG) and body == BIG,
      f"{st} {len(body)}B")

st, _, body = get("/static/big.bin", {"If-None-Match": big_etag})
check("large file ETag -> 304", st == 304 and body == b"", st)

st, hs, body = get("/static/big.bin", {"Range": "bytes=1000-1999"})
check("large file Range 1000-1999", st == 206 and body == BIG[1000:2000],
      f"{st} {len(body)}B")
check("large Content-Range", hs.get("content-range") == "bytes 1000-1999/1048576",
      hs.get("content-range", ""))

st, _, body = get("/static/big.bin", {"Range": "bytes=-10"})
check("large file suffix Range", st == 206 and body == BIG[-10:], f"{st} {len(body)}B")

failed = results.count(False)
print(f"\n{len(results)} checks, {failed} failed")
sys.exit(1 if failed else 0)
