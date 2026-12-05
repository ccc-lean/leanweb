"""爬蟲端到端測試：對示範伺服器執行 crawl，檢查 BFS、同主機限制、片段處理與頁數上限。
用法：python3 tests/test_crawl.py <crawl 執行檔> <demo 伺服器連接埠>"""
import re
import subprocess
import sys

crawl, port = sys.argv[1], sys.argv[2]
base = f"http://127.0.0.1:{port}"
out = subprocess.run([crawl, f"{base}/page/1", "20", "0", "1"], capture_output=True, text=True, timeout=120)
lines = out.stdout.strip().splitlines()
pages = [l for l in lines if re.match(r"^\d{3} ", l)]
urls = [l.split()[-1] for l in pages]
checks = []


def check(name, ok):
    checks.append(ok)
    print("PASS" if ok else "FAIL", name)


check("crawl exits 0", out.returncode == 0)
check("visits exactly maxPages (20)", len(pages) == 20 and lines[-1] == "done: 20 pages")
check("all visited pages returned 200", all(l.startswith("200 ") for l in pages))
check("seed page visited first", urls[0] == f"{base}/page/1")
check("no duplicate URLs", len(set(urls)) == len(urls))
check("external link not followed", not any("example.org" in u for u in urls))
check("fragment dropped, query kept", f"{base}/hello/x?y=1" in urls)
check("only same-origin URLs visited", all(u.startswith(base) for u in urls))
failed = checks.count(False)
print(f"\n{len(checks)} checks, {failed} failed")
sys.exit(1 if failed else 0)
