//! leanweb 的 TLS 後端（rustls）。
//!
//! 採用 sans-IO 設計：本函式庫不做任何網路 I/O。
//! Lean 端負責 socket 收發，把收到的密文用 `leantls_feed` 餵進來，
//! 再用 `leantls_take_outgoing` 取出要送出的密文；
//! 應用資料用 `leantls_write_plain` 加密，用 `leantls_take_plain` 取得解密後的資料。
//! 每個 session 只會被單一執行緒使用，因此不需要內部鎖。

use rustls::pki_types::{CertificateDer, PrivateKeyDer, ServerName};
use rustls::{ClientConfig, ClientConnection, RootCertStore, ServerConfig, ServerConnection};
use std::ffi::CStr;
use std::fs::File;
use std::io::{BufReader, ErrorKind, Read, Write};
use std::os::raw::c_char;
use std::sync::Arc;

enum Tls {
    Client(ClientConnection),
    Server(ServerConnection),
}

macro_rules! with_conn {
    ($tls:expr, $c:ident => $body:expr) => {
        match $tls {
            Tls::Client($c) => $body,
            Tls::Server($c) => $body,
        }
    };
}

/// 一個 TLS 連線的完整狀態。
pub struct Session {
    tls: Tls,
    outgoing: Vec<u8>,
    plain: Vec<u8>,
    peer_closed: bool,
}

impl Session {
    /// 把 rustls 想送出的密文全部搬到 `outgoing`。
    fn drain_outgoing(&mut self) -> Result<(), String> {
        while with_conn!(&self.tls, c => c.wants_write()) {
            with_conn!(&mut self.tls, c => c.write_tls(&mut self.outgoing))
                .map_err(|e| e.to_string())?;
        }
        Ok(())
    }

    /// 把解密後可讀的明文搬到 `plain`。
    fn drain_plain(&mut self) -> Result<(), String> {
        let mut buf = [0u8; 16384];
        loop {
            match with_conn!(&mut self.tls, c => c.reader().read(&mut buf)) {
                Ok(0) => {
                    self.peer_closed = true;
                    break;
                }
                Ok(n) => self.plain.extend_from_slice(&buf[..n]),
                Err(e) if e.kind() == ErrorKind::WouldBlock => break,
                Err(e) => return Err(e.to_string()),
            }
        }
        Ok(())
    }

    /// 餵入從網路收到的密文。
    ///
    /// rustls 的記錄層緩衝有上限（約 16KB 密文），因此必須「讀一段、處理一段」交替進行，
    /// 不能一次把整個輸入都塞進去再處理。
    fn feed(&mut self, data: &[u8]) -> Result<(), String> {
        const STEP: usize = 4096;
        let mut pos = 0usize;
        let mut result: Result<(), String> = Ok(());
        while pos < data.len() {
            let end = (pos + STEP).min(data.len());
            let mut slice: &[u8] = &data[pos..end];
            let before = slice.len();
            match with_conn!(&mut self.tls, c => c.read_tls(&mut slice)) {
                Ok(0) => break,
                Ok(_) => pos += before - slice.len(),
                Err(e) => {
                    result = Err(e.to_string());
                    break;
                }
            }
            if let Err(e) = with_conn!(&mut self.tls, c => c.process_new_packets()) {
                result = Err(e.to_string());
                break;
            }
            if let Err(e) = self.drain_plain() {
                result = Err(e);
                break;
            }
        }
        // 即使出錯也要先送出 TLS 警示訊息
        let _ = self.drain_outgoing();
        result
    }

    /// 加密應用資料。rustls 的發送緩衝有上限，因此分段寫入，每段之後把密文搬到 `outgoing`。
    fn write_plain(&mut self, data: &[u8]) -> Result<(), String> {
        const CHUNK: usize = 16384;
        for chunk in data.chunks(CHUNK) {
            with_conn!(&mut self.tls, c => c.writer().write_all(chunk)).map_err(|e| e.to_string())?;
            self.drain_outgoing()?;
        }
        Ok(())
    }

    fn state(&self) -> u32 {
        let handshaking = with_conn!(&self.tls, c => c.is_handshaking());
        let wants_read = with_conn!(&self.tls, c => c.wants_read());
        (handshaking as u32) | ((self.peer_closed as u32) << 1) | ((wants_read as u32) << 2)
    }
}

unsafe fn cstr<'a>(p: *const c_char) -> Result<&'a str, String> {
    if p.is_null() {
        return Err("null string".into());
    }
    CStr::from_ptr(p).to_str().map_err(|e| e.to_string())
}

unsafe fn session<'a>(h: u64) -> &'a mut Session {
    &mut *(h as *mut Session)
}

unsafe fn write_err(err: *mut c_char, errlen: usize, msg: &str) {
    if err.is_null() || errlen == 0 {
        return;
    }
    let bytes = msg.as_bytes();
    let n = bytes.len().min(errlen - 1);
    std::ptr::copy_nonoverlapping(bytes.as_ptr(), err as *mut u8, n);
    *err.add(n) = 0;
}

fn load_certs(path: &str) -> Result<Vec<CertificateDer<'static>>, String> {
    let f = File::open(path).map_err(|e| format!("open {path}: {e}"))?;
    let mut r = BufReader::new(f);
    rustls_pemfile::certs(&mut r)
        .collect::<Result<Vec<_>, _>>()
        .map_err(|e| format!("parse certs {path}: {e}"))
}

fn load_key(path: &str) -> Result<PrivateKeyDer<'static>, String> {
    let f = File::open(path).map_err(|e| format!("open {path}: {e}"))?;
    let mut r = BufReader::new(f);
    rustls_pemfile::private_key(&mut r)
        .map_err(|e| format!("parse key {path}: {e}"))?
        .ok_or_else(|| format!("no private key in {path}"))
}

fn box_session(tls: Tls) -> Result<u64, String> {
    let mut s = Session { tls, outgoing: Vec::new(), plain: Vec::new(), peer_closed: false };
    // 客戶端的 ClientHello、伺服器端的初始狀態都需要先取出
    s.drain_outgoing()?;
    Ok(Box::into_raw(Box::new(s)) as u64)
}

/// 建立客戶端 session。`ca_file` 為空字串時使用內建的 Mozilla 根憑證。
#[no_mangle]
pub unsafe extern "C" fn leantls_client_new(
    host: *const c_char,
    ca_file: *const c_char,
    err: *mut c_char,
    errlen: usize,
) -> u64 {
    let run = || -> Result<u64, String> {
        let host = cstr(host)?;
        let ca = cstr(ca_file)?;
        let mut roots = RootCertStore::empty();
        if ca.is_empty() {
            roots.extend(webpki_roots::TLS_SERVER_ROOTS.iter().cloned());
        } else {
            for c in load_certs(ca)? {
                roots.add(c).map_err(|e| e.to_string())?;
            }
        }
        let config = ClientConfig::builder()
            .with_root_certificates(roots)
            .with_no_client_auth();
        let name = ServerName::try_from(host.to_string()).map_err(|e| format!("bad host {host}: {e}"))?;
        let conn = ClientConnection::new(Arc::new(config), name).map_err(|e| e.to_string())?;
        box_session(Tls::Client(conn))
    };
    match run() {
        Ok(h) => h,
        Err(e) => {
            write_err(err, errlen, &e);
            0
        }
    }
}

/// 建立伺服器端 session（讀取 PEM 格式的憑證鏈與私鑰）。
#[no_mangle]
pub unsafe extern "C" fn leantls_server_new(
    cert_file: *const c_char,
    key_file: *const c_char,
    err: *mut c_char,
    errlen: usize,
) -> u64 {
    let run = || -> Result<u64, String> {
        let certs = load_certs(cstr(cert_file)?)?;
        let key = load_key(cstr(key_file)?)?;
        let config = ServerConfig::builder()
            .with_no_client_auth()
            .with_single_cert(certs, key)
            .map_err(|e| e.to_string())?;
        let conn = ServerConnection::new(Arc::new(config)).map_err(|e| e.to_string())?;
        box_session(Tls::Server(conn))
    };
    match run() {
        Ok(h) => h,
        Err(e) => {
            write_err(err, errlen, &e);
            0
        }
    }
}

#[no_mangle]
pub unsafe extern "C" fn leantls_free(h: u64) {
    if h != 0 {
        drop(Box::from_raw(h as *mut Session));
    }
}

/// 餵入密文。成功回傳 0，失敗回傳 -1 並寫入錯誤訊息。
#[no_mangle]
pub unsafe extern "C" fn leantls_feed(
    h: u64,
    data: *const u8,
    len: usize,
    err: *mut c_char,
    errlen: usize,
) -> i32 {
    let bytes = if len == 0 { &[][..] } else { std::slice::from_raw_parts(data, len) };
    match session(h).feed(bytes) {
        Ok(()) => 0,
        Err(e) => {
            write_err(err, errlen, &e);
            -1
        }
    }
}

#[no_mangle]
pub unsafe extern "C" fn leantls_outgoing_len(h: u64) -> usize {
    session(h).outgoing.len()
}

/// 取出待送出的密文（最多 `cap` 位元組），回傳實際取出的長度。
#[no_mangle]
pub unsafe extern "C" fn leantls_take_outgoing(h: u64, dst: *mut u8, cap: usize) -> usize {
    let s = session(h);
    let n = s.outgoing.len().min(cap);
    std::ptr::copy_nonoverlapping(s.outgoing.as_ptr(), dst, n);
    s.outgoing.drain(..n);
    n
}

/// 加密應用資料。成功回傳 0，失敗回傳 -1。
#[no_mangle]
pub unsafe extern "C" fn leantls_write_plain(
    h: u64,
    data: *const u8,
    len: usize,
    err: *mut c_char,
    errlen: usize,
) -> i32 {
    let bytes = if len == 0 { &[][..] } else { std::slice::from_raw_parts(data, len) };
    match session(h).write_plain(bytes) {
        Ok(()) => 0,
        Err(e) => {
            write_err(err, errlen, &e);
            -1
        }
    }
}

#[no_mangle]
pub unsafe extern "C" fn leantls_plain_len(h: u64) -> usize {
    session(h).plain.len()
}

/// 取出已解密的明文（最多 `cap` 位元組），回傳實際取出的長度。
#[no_mangle]
pub unsafe extern "C" fn leantls_take_plain(h: u64, dst: *mut u8, cap: usize) -> usize {
    let s = session(h);
    let n = s.plain.len().min(cap);
    std::ptr::copy_nonoverlapping(s.plain.as_ptr(), dst, n);
    s.plain.drain(..n);
    n
}

/// 狀態位元：bit0 = 握手中，bit1 = 對方已關閉，bit2 = rustls 需要更多密文。
#[no_mangle]
pub unsafe extern "C" fn leantls_state(h: u64) -> u32 {
    session(h).state()
}
