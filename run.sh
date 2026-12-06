set -x
sh tls/build.sh
lake build demo crawl clienttest cryptotest
./.lake/build/bin/webapp 8080     # 然後開啟 http://127.0.0.1:8080/