"""留言板的瀏覽器端到端測試（Playwright + Chromium，無頭模式）。
用法：python3 tests/e2e_browser.py <連接埠> [截圖輸出路徑]
需要：pip install playwright 與已安裝的 Chromium（PLAYWRIGHT_BROWSERS_PATH 可指定）。"""
import os
import sys

from playwright.sync_api import sync_playwright

PORT = sys.argv[1]
SHOT = sys.argv[2] if len(sys.argv) > 2 else None
BASE = f"http://127.0.0.1:{PORT}/"
results = []


def check(name, ok, detail=""):
    results.append(bool(ok))
    print(("PASS" if ok else "FAIL"), name, detail)


def list_texts(page):
    return page.locator("#messages li").all_inner_texts()


with sync_playwright() as p:
    browser = p.chromium.launch(headless=True)
    ctx1 = browser.new_context()
    ctx2 = browser.new_context()
    page1 = ctx1.new_page()
    page2 = ctx2.new_page()
    errors = []
    for pg in (page1, page2):
        pg.on("pageerror", lambda e: errors.append(str(e)))
        pg.on("console", lambda m: errors.append(m.text) if m.type == "error" else None)

    # 先用 REST 建立 60 則留言，讓列表超過一頁（50 則），以測試「載入更早的留言」
    import json as _json
    import urllib.request as _ur
    for i in range(60):
        req = _ur.Request(BASE + "api/messages", data=_json.dumps({"author": "bulk", "text": f"old{i}"}).encode(),
                          headers={"content-type": "application/json"}, method="POST")
        _ur.urlopen(req, timeout=5).read()

    page1.goto(BASE)
    page1.wait_for_selector("#ws-status.ok", timeout=10000)
    page1.wait_for_selector("#messages li", timeout=5000)
    check("first page shows 50 messages and the load-older button",
          len(list_texts(page1)) == 50 and page1.is_visible("#load-older"), str(len(list_texts(page1))))
    page1.click("#load-older")
    page1.wait_for_function("document.querySelectorAll('#messages li').length > 50", timeout=5000)
    check("load-older prepends the remaining older messages",
          "bulk: old0" in list_texts(page1) and list_texts(page1)[0] == "bulk: old0")
    check("websocket connected (status badge)", page1.inner_text("#ws-status") == "已連線")

    # 1. fetch 送出 -> 伺服器廣播 -> 頁面即時出現（驗證 fetch + WebSocket 推播）
    page1.fill("#fetch-form input[name=author]", "browser")
    page1.fill("#fetch-form input[name=text]", "fetch from browser")
    page1.click("#fetch-form button")
    page1.wait_for_selector("#fetch-status:has-text('已送出')", timeout=5000)
    page1.wait_for_selector("#messages li:has-text('browser: fetch from browser')", timeout=5000)
    check("fetch POST shows status and live-pushed message",
          "browser: fetch from browser" in list_texts(page1))

    # 2. HTML 表單（不經 JavaScript 的一般送出）-> 303 -> 頁面重新載入後可見
    page1.fill("#form-post input[name=author]", "form user")
    page1.fill("#form-post input[name=text]", "via html form")
    with page1.expect_navigation():
        page1.click("#form-post button")
    page1.wait_for_selector("#messages li:has-text('form user: via html form')", timeout=5000)
    check("HTML form POST -> redirect -> message listed",
          page1.url.endswith("/#guestbook") and "form user: via html form" in list_texts(page1), page1.url)

    # 3. 第二個分頁載入時應看到既有訊息（fetch 初次載入）
    page2.goto(BASE)
    page2.wait_for_selector("#ws-status.ok", timeout=10000)
    page2.wait_for_selector("#messages li:has-text('browser: fetch from browser')", timeout=5000)
    check("second client loads existing messages via fetch",
          "form user: via html form" in list_texts(page2))

    # 4. WebSocket 聊天：分頁 1 送出 -> 分頁 2 即時收到
    page1.fill("#ws-input", "realtime hello")
    page1.click("#ws-form button")
    page2.wait_for_selector("#messages li:has-text('chat: realtime hello')", timeout=5000)
    check("websocket chat broadcast to other client",
          "chat: realtime hello" in list_texts(page2))

    # 5. 分頁 2 的 fetch 送出 -> 分頁 1 即時收到（雙向）
    page2.fill("#fetch-form input[name=author]", "second")
    page2.fill("#fetch-form input[name=text]", "from page two")
    page2.click("#fetch-form button")
    page1.wait_for_selector("#messages li:has-text('second: from page two')", timeout=5000)
    check("fetch from one client pushed to another", True)

    # 6. 計數與無 JS 錯誤
    check("message counter matches list", page1.inner_text("#count") == str(len(list_texts(page1))))
    check("no JavaScript errors", not errors, "; ".join(errors)[:200])

    if SHOT:
        page1.screenshot(path=SHOT, full_page=True)
        print("screenshot:", SHOT)
    browser.close()

failed = results.count(False)
print(f"\n{len(results)} checks, {failed} failed")
sys.exit(1 if failed else 0)
