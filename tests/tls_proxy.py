"""TLS 終止代理（僅供測試用途）：HTTPS/WSS 連線 -> 明文 leanweb。
用法：python3 tests/tls_proxy.py <listen_port> <backend_port> <cert.pem> <key.pem>
正式環境請改用 Caddy、Nginx 等成熟的反向代理。"""
import socket
import ssl
import sys
import threading


def pipe(src, dst):
    try:
        while True:
            data = src.recv(65536)
            if not data:
                break
            dst.sendall(data)
    except OSError:
        pass
    finally:
        for s in (src, dst):
            try:
                s.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass


def handle(tls_conn, backend_port):
    backend = socket.create_connection(("127.0.0.1", backend_port))
    t = threading.Thread(target=pipe, args=(backend, tls_conn), daemon=True)
    t.start()
    pipe(tls_conn, backend)
    t.join(timeout=1)
    tls_conn.close()
    backend.close()


def main():
    listen_port, backend_port, cert, key = int(sys.argv[1]), int(sys.argv[2]), sys.argv[3], sys.argv[4]
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.load_cert_chain(cert, key)
    srv = socket.create_server(("127.0.0.1", listen_port))
    while True:
        raw, _ = srv.accept()
        try:
            tls = ctx.wrap_socket(raw, server_side=True)
        except OSError:
            raw.close()
            continue
        threading.Thread(target=handle, args=(tls, backend_port), daemon=True).start()


if __name__ == "__main__":
    main()
