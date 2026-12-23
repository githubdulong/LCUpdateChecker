#!/bin/bash
# WebDAV 真协议联调：在本机起 wsgidav 服务端，Basic / Digest / 302 重定向 /
# HTTPS 自签各跑一轮 tests/webdav_integration.m（50MB 上传下载 + SHA-256）。
# 服务端不可用（无 wsgidav 且临时 venv 安装失败）直接报错退出，绝不假装通过。
# 可选: LCUC_WEBDAV_RUN_TIMEOUT=1 加跑超时轮（约 30s）；LCUC_WEBDAV_KEEP=1 保留临时目录。
set -u
cd "$(dirname "$0")/.." || exit 2
WORK="$(mktemp -d "${TMPDIR:-/tmp}/lcuc-webdav-it.XXXXXX")"
DAV_USER="lcuc_test"
DAV_PASS="Lcuc-Test-Pass-123"
SERVER_PID=""
REDIRECT_PID=""
FAILURES=0
SKIPS=0

cleanup() {
  [ -n "$REDIRECT_PID" ] && kill "$REDIRECT_PID" 2>/dev/null
  [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null
  if [ "${LCUC_WEBDAV_KEEP:-0}" = "1" ]; then
    echo "kept work dir: $WORK"
  else
    rm -rf "$WORK"
  fi
}
trap cleanup EXIT

echo "== compile harness =="
if command -v xcrun >/dev/null 2>&1; then
  xcrun --sdk macosx clang -fobjc-arc -framework Foundation -I. \
    tests/webdav_integration.m -o "$WORK/webdav_integration" || { echo "ERROR: harness 编译失败"; exit 2; }
else
  clang -fobjc-arc -framework Foundation -I. \
    tests/webdav_integration.m -o "$WORK/webdav_integration" || { echo "ERROR: harness 编译失败"; exit 2; }
fi

echo "== locate wsgidav =="
WSGIDAV=""
if command -v wsgidav >/dev/null 2>&1; then
  WSGIDAV="$(command -v wsgidav)"
elif [ "${LCUC_WEBDAV_NO_INSTALL:-0}" != "1" ] && command -v python3 >/dev/null 2>&1; then
  echo "wsgidav not found; installing into temp venv (needs network)..."
  if python3 -m venv "$WORK/venv" >"$WORK/venv.log" 2>&1 &&
     "$WORK/venv/bin/pip" install -q wsgidav cheroot >>"$WORK/venv.log" 2>&1 &&
     [ -x "$WORK/venv/bin/wsgidav" ]; then
    WSGIDAV="$WORK/venv/bin/wsgidav"
  else
    echo "ERROR: wsgidav 不可用且临时 venv 安装失败，联调未运行（不是通过）。"
    tail -n 20 "$WORK/venv.log" 2>/dev/null
    echo "手动安装后重试: python3 -m pip install --user wsgidav cheroot"
    exit 3
  fi
else
  echo "ERROR: wsgidav 不可用，联调未运行（不是通过）。"
  echo "手动安装后重试: python3 -m pip install --user wsgidav cheroot"
  exit 3
fi
echo "wsgidav: $WSGIDAV"
"$WSGIDAV" --version 2>/dev/null || true

free_port() {
  python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()'
}
wait_port() { # port pid logfile
  local i=0
  while [ $i -lt 75 ]; do
    if ! kill -0 "$2" 2>/dev/null; then
      echo "ERROR: 服务端进程已退出，日志:"; tail -n 30 "$3"; return 1
    fi
    if python3 -c "import socket,sys; s=socket.socket(); s.settimeout(0.3); sys.exit(0 if s.connect_ex(('127.0.0.1',$1))==0 else 1)" 2>/dev/null; then
      return 0
    fi
    sleep 0.2; i=$((i+1))
  done
  echo "ERROR: 服务端 15s 内未监听 $1，日志:"; tail -n 30 "$3"; return 1
}
stop_server() {
  [ -n "$REDIRECT_PID" ] && { kill "$REDIRECT_PID" 2>/dev/null; wait "$REDIRECT_PID" 2>/dev/null; REDIRECT_PID=""; }
  [ -n "$SERVER_PID" ] && { kill "$SERVER_PID" 2>/dev/null; wait "$SERVER_PID" 2>/dev/null; SERVER_PID=""; }
}
# start_server <basic|digest> <port> <root> [cert key]
start_server() {
  local mode="$1" port="$2" root="$3" cert="${4:-}" key="${5:-}"
  local accept_basic=false accept_digest=false default_digest=false
  if [ "$mode" = "basic" ]; then accept_basic=true; else accept_digest=true; default_digest=true; fi
  mkdir -p "$root"
  {
    echo "host: 127.0.0.1"
    echo "port: $port"
    echo "server: cheroot"
    echo "provider_mapping:"
    echo "  \"/dav\": \"$root\""
    echo "http_authenticator:"
    echo "  domain_controller: null"
    echo "  accept_basic: $accept_basic"
    echo "  accept_digest: $accept_digest"
    echo "  default_to_digest: $default_digest"
    echo "simple_dc:"
    echo "  user_mapping:"
    echo "    \"*\":"
    echo "      \"$DAV_USER\":"
    echo "        password: \"$DAV_PASS\""
    echo "dir_browser:"
    echo "  enable: false"
    echo "verbose: 2"
    if [ -n "$cert" ]; then
      echo "ssl_certificate: \"$cert\""
      echo "ssl_private_key: \"$key\""
    fi
  } > "$WORK/wsgidav-$mode-$port.yaml"
  "$WSGIDAV" --config "$WORK/wsgidav-$mode-$port.yaml" >"$WORK/server-$mode-$port.log" 2>&1 &
  SERVER_PID=$!
  wait_port "$port" "$SERVER_PID" "$WORK/server-$mode-$port.log"
}
run_round() { # name baseURL folder [mode-env]
  local name="$1" url="$2" folder="$3" mode="${4:-}"
  echo ""
  echo "===== round: $name ($url folder=$folder ${mode:+mode=$mode}) ====="
  if LCUC_WEBDAV_MODE="$mode" "$WORK/webdav_integration" "$url" "$DAV_USER" "$DAV_PASS" "$folder"; then
    echo "----- round $name: PASS -----"
  else
    echo "----- round $name: FAIL -----"
    FAILURES=$((FAILURES+1))
  fi
}

# 中文/空格多级文件夹且预先不存在 -> 覆盖 MKCOL 逐级建
FOLDER_BASE="LCUC 备份 测试/子 目录"

for mode in basic digest; do
  port="$(free_port)"
  if start_server "$mode" "$port" "$WORK/root-$mode"; then
    run_round "$mode" "http://127.0.0.1:$port/dav" "$FOLDER_BASE-$mode-$$"
  else
    echo "----- round $mode: FAIL (server start) -----"; FAILURES=$((FAILURES+1))
  fi
  stop_server
done

# 302 重定向轮：/redir/* -> 真服务端 /dav/*，验证 PROPFIND/PUT 等方法不被降成 GET
port="$(free_port)"; rport="$(free_port)"
if start_server basic "$port" "$WORK/root-redirect"; then
  cat > "$WORK/redirector.py" <<'PY'
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
target = int(sys.argv[2])
class H(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def _handle(self):
        length = int(self.headers.get("Content-Length") or 0)
        remaining = length
        while remaining > 0:  # 先收完 body 再 302，客户端应保留方法重发
            chunk = self.rfile.read(min(1 << 20, remaining))
            if not chunk: break
            remaining -= len(chunk)
        path = self.path
        if path.startswith("/redir"):
            path = "/dav" + path[len("/redir"):]
        self.send_response(302)
        self.send_header("Location", "http://127.0.0.1:%d%s" % (target, path))
        self.send_header("Content-Length", "0")
        self.end_headers()
    do_GET = do_HEAD = do_PUT = do_DELETE = do_OPTIONS = _handle
    def __getattr__(self, name):
        if name.startswith("do_"):
            return self._handle
        raise AttributeError(name)
    def log_message(self, fmt, *args):
        sys.stderr.write("redirect %s %s\n" % (self.command, self.path))
ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
PY
  python3 "$WORK/redirector.py" "$rport" "$port" >"$WORK/redirector.log" 2>&1 &
  REDIRECT_PID=$!
  if wait_port "$rport" "$REDIRECT_PID" "$WORK/redirector.log"; then
    run_round "redirect-302" "http://127.0.0.1:$rport/redir" "$FOLDER_BASE-redirect-$$"
  else
    echo "----- round redirect-302: FAIL (redirector start) -----"; FAILURES=$((FAILURES+1))
  fi
else
  echo "----- round redirect-302: FAIL (server start) -----"; FAILURES=$((FAILURES+1))
fi
stop_server

# HTTPS 自签轮：证书必须被拒并报证书错误（不绕过）
if command -v openssl >/dev/null 2>&1; then
  if openssl req -x509 -newkey rsa:2048 -keyout "$WORK/key.pem" -out "$WORK/cert.pem" \
       -days 1 -nodes -subj "/CN=127.0.0.1" -addext "subjectAltName=IP:127.0.0.1" \
       >"$WORK/openssl.log" 2>&1 ||
     openssl req -x509 -newkey rsa:2048 -keyout "$WORK/key.pem" -out "$WORK/cert.pem" \
       -days 1 -nodes -subj "/CN=127.0.0.1" >>"$WORK/openssl.log" 2>&1; then
    port="$(free_port)"
    if start_server basic "$port" "$WORK/root-https" "$WORK/cert.pem" "$WORK/key.pem"; then
      run_round "https-selfsigned-rejected" "https://127.0.0.1:$port/dav" "$FOLDER_BASE-https-$$" "cert-error"
    else
      echo "----- round https-selfsigned-rejected: FAIL (server start) -----"; FAILURES=$((FAILURES+1))
    fi
    stop_server
  else
    echo "SKIP https-selfsigned-rejected: openssl 生成证书失败"; tail -n 5 "$WORK/openssl.log"; SKIPS=$((SKIPS+1))
  fi
else
  echo "SKIP https-selfsigned-rejected: 无 openssl"; SKIPS=$((SKIPS+1))
fi

# 超时轮（可选，约 30s）：监听但永不响应
if [ "${LCUC_WEBDAV_RUN_TIMEOUT:-0}" = "1" ]; then
  port="$(free_port)"
  python3 -c "
import socket, time
s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(('127.0.0.1', $port)); s.listen(5)
conns = []
end = time.time() + 120
s.settimeout(1)
while time.time() < end:
    try:
        c, _ = s.accept(); conns.append(c)
    except socket.timeout:
        pass
" >"$WORK/blackhole.log" 2>&1 &
  SERVER_PID=$!
  if wait_port "$port" "$SERVER_PID" "$WORK/blackhole.log"; then
    run_round "timeout" "http://127.0.0.1:$port/dav" "$FOLDER_BASE-timeout-$$" "timeout"
  else
    echo "----- round timeout: FAIL (listener start) -----"; FAILURES=$((FAILURES+1))
  fi
  stop_server
else
  echo "SKIP timeout round (set LCUC_WEBDAV_RUN_TIMEOUT=1 to run, ~30s)"
  SKIPS=$((SKIPS+1))
fi

echo ""
echo "===== SUMMARY: failures=$FAILURES skips=$SKIPS ====="
[ "$FAILURES" -eq 0 ]
