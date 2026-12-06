#!/bin/sh
# 產生測試用的 CA 與由 CA 簽發的伺服器憑證（SAN 含 127.0.0.1 與 localhost）。
# 輸出到 $1（預設 /tmp/leanweb-tls）：ca.pem（信任錨）、chain.pem（伺服器憑證鏈）、key.pem（私鑰）。
set -e
OUT="${1:-/tmp/leanweb-tls}"
mkdir -p "$OUT"
cd "$OUT"
openssl req -x509 -newkey rsa:2048 -nodes -keyout ca-key.pem -out ca.pem -days 2 \
  -subj "/CN=leanweb test CA" \
  -addext "basicConstraints=critical,CA:TRUE" -addext "keyUsage=critical,keyCertSign,cRLSign" 2>/dev/null
openssl req -newkey rsa:2048 -nodes -keyout key.pem -out leaf.csr -subj "/CN=localhost" 2>/dev/null
printf "subjectAltName=IP:127.0.0.1,DNS:localhost\nbasicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature,keyEncipherment\nextendedKeyUsage=serverAuth\n" > leaf.ext
openssl x509 -req -in leaf.csr -CA ca.pem -CAkey ca-key.pem -CAcreateserial -out leaf.pem -days 2 -extfile leaf.ext 2>/dev/null
cat leaf.pem ca.pem > chain.pem
echo "test certificates written to $OUT"
