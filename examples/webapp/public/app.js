// 前端：fetch（讀取與送出 JSON）、WebSocket（即時推播與聊天）、表單（由瀏覽器直接送出）。
(function () {
  const list = document.getElementById('messages');
  const count = document.getElementById('count');
  const status = document.getElementById('ws-status');

  function render(m) {
    if (list.querySelector('[data-id="' + m.id + '"]')) return; // 避免重複（fetch 載入與 WebSocket 推播可能重疊）
    const li = document.createElement('li');
    li.dataset.id = m.id;
    li.textContent = m.author + ': ' + m.text;
    list.appendChild(li);
    count.textContent = String(list.children.length);
  }

  // fetch：載入既有訊息
  async function loadMessages() {
    const res = await fetch('/api/messages');
    const data = await res.json();
    data.forEach(render);
  }

  // WebSocket：即時推播，斷線後指數退避重連
  let ws = null;
  let retryMs = 500;
  function connect() {
    const proto = location.protocol === 'https:' ? 'wss' : 'ws';
    ws = new WebSocket(proto + '://' + location.host + '/ws');
    ws.onopen = function () {
      status.textContent = '已連線';
      status.className = 'badge ok';
      retryMs = 500;
    };
    ws.onclose = function () {
      status.textContent = '已中斷，重新連線…';
      status.className = 'badge bad';
      setTimeout(connect, retryMs);
      retryMs = Math.min(retryMs * 2, 10000);
    };
    ws.onmessage = function (e) {
      const ev = JSON.parse(e.data);
      if (ev.type === 'message') render(ev.message);
    };
  }

  // WebSocket 聊天表單
  document.getElementById('ws-form').addEventListener('submit', function (e) {
    e.preventDefault();
    const input = document.getElementById('ws-input');
    const text = input.value.trim();
    if (text && ws && ws.readyState === WebSocket.OPEN) {
      ws.send(JSON.stringify({ author: 'chat', text: text }));
      input.value = '';
    }
  });

  // fetch 表單：以 JSON POST 送出，結果透過 WebSocket 推播顯示
  document.getElementById('fetch-form').addEventListener('submit', async function (e) {
    e.preventDefault();
    const form = e.target;
    const out = document.getElementById('fetch-status');
    const res = await fetch('/api/messages', {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ author: form.author.value, text: form.text.value })
    });
    const data = await res.json();
    if (res.ok) {
      out.textContent = '已送出（id ' + data.id + '）';
      form.text.value = '';
    } else {
      out.textContent = '失敗：' + (data.error || res.status);
    }
  });

  loadMessages();
  connect();
})();
