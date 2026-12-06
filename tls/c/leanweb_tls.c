/* Lean 4 的 FFI 薄包裝：把 Lean 物件（String、ByteArray、IO 結果）轉為 Rust C ABI 的呼叫。 */
#include <lean/lean.h>
#include <stdint.h>
#include <stddef.h>
#include <string.h>
#include <signal.h>

uint64_t leantls_client_new(const char* host, const char* ca, char* err, size_t errlen);
uint64_t leantls_server_new(const char* cert, const char* key, char* err, size_t errlen);
void leantls_free(uint64_t h);
int32_t leantls_feed(uint64_t h, const uint8_t* data, size_t len, char* err, size_t errlen);
size_t leantls_outgoing_len(uint64_t h);
size_t leantls_take_outgoing(uint64_t h, uint8_t* dst, size_t cap);
int32_t leantls_write_plain(uint64_t h, const uint8_t* data, size_t len, char* err, size_t errlen);
size_t leantls_plain_len(uint64_t h);
size_t leantls_take_plain(uint64_t h, uint8_t* dst, size_t cap);
uint32_t leantls_state(uint64_t h);

static lean_obj_res io_user_error(const char* msg) {
  return lean_io_result_mk_error(lean_mk_io_user_error(lean_mk_string(msg)));
}

static lean_obj_res byte_array_from(const uint8_t* p, size_t n) {
  lean_object* a = lean_alloc_sarray(1, n, n);
  if (n > 0) memcpy(lean_sarray_cptr(a), p, n);
  return a;
}

LEAN_EXPORT lean_obj_res leanweb_tls_client_new(b_lean_obj_arg host, b_lean_obj_arg ca, lean_obj_arg w) {
  (void)w;
  char err[512] = {0};
  uint64_t h = leantls_client_new(lean_string_cstr(host), lean_string_cstr(ca), err, sizeof err);
  if (h == 0) return io_user_error(err);
  return lean_io_result_mk_ok(lean_box_uint64(h));
}

LEAN_EXPORT lean_obj_res leanweb_tls_server_new(b_lean_obj_arg cert, b_lean_obj_arg key, lean_obj_arg w) {
  (void)w;
  char err[512] = {0};
  uint64_t h = leantls_server_new(lean_string_cstr(cert), lean_string_cstr(key), err, sizeof err);
  if (h == 0) return io_user_error(err);
  return lean_io_result_mk_ok(lean_box_uint64(h));
}

LEAN_EXPORT lean_obj_res leanweb_tls_free(uint64_t h, lean_obj_arg w) {
  (void)w;
  leantls_free(h);
  return lean_io_result_mk_ok(lean_box(0));
}

LEAN_EXPORT lean_obj_res leanweb_tls_feed(uint64_t h, b_lean_obj_arg data, lean_obj_arg w) {
  (void)w;
  char err[512] = {0};
  if (leantls_feed(h, lean_sarray_cptr(data), lean_sarray_size(data), err, sizeof err) != 0)
    return io_user_error(err);
  return lean_io_result_mk_ok(lean_box(0));
}

LEAN_EXPORT lean_obj_res leanweb_tls_outgoing(uint64_t h, lean_obj_arg w) {
  (void)w;
  size_t n = leantls_outgoing_len(h);
  lean_object* a = lean_alloc_sarray(1, n, n);
  if (n > 0) leantls_take_outgoing(h, lean_sarray_cptr(a), n);
  return lean_io_result_mk_ok(a);
}

LEAN_EXPORT lean_obj_res leanweb_tls_write(uint64_t h, b_lean_obj_arg data, lean_obj_arg w) {
  (void)w;
  char err[512] = {0};
  if (leantls_write_plain(h, lean_sarray_cptr(data), lean_sarray_size(data), err, sizeof err) != 0)
    return io_user_error(err);
  return lean_io_result_mk_ok(lean_box(0));
}

LEAN_EXPORT lean_obj_res leanweb_tls_plain(uint64_t h, lean_obj_arg w) {
  (void)w;
  size_t n = leantls_plain_len(h);
  lean_object* a = lean_alloc_sarray(1, n, n);
  if (n > 0) leantls_take_plain(h, lean_sarray_cptr(a), n);
  return lean_io_result_mk_ok(a);
}

LEAN_EXPORT lean_obj_res leanweb_tls_state(uint64_t h, lean_obj_arg w) {
  (void)w;
  return lean_io_result_mk_ok(lean_box_uint32(leantls_state(h)));
}

/* 優雅關閉：SIGTERM / SIGINT 只設定旗標，由 Lean 端的 accept 迴圈輪詢。 */
static volatile sig_atomic_t leanweb_stop_flag = 0;
static void leanweb_on_stop(int sig) { (void)sig; leanweb_stop_flag = 1; }

LEAN_EXPORT lean_obj_res leanweb_install_stop_handler(lean_obj_arg w) {
  (void)w;
  signal(SIGTERM, leanweb_on_stop);
  signal(SIGINT, leanweb_on_stop);
  return lean_io_result_mk_ok(lean_box(0));
}

LEAN_EXPORT lean_obj_res leanweb_stop_requested(lean_obj_arg w) {
  (void)w;
  return lean_io_result_mk_ok(lean_box(leanweb_stop_flag != 0));
}
