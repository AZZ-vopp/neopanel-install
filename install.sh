#!/usr/bin/env bash
# NeoPanel — cài trên VPS có aaPanel, không dùng Docker (kiểu XiaoV2Board).
#
#   bash <(curl -fsSL https://raw.githubusercontent.com/AZZ-vopp/neopanel-install/main/install.sh)
#
# Trước khi chạy (trong aaPanel):
#   1. App Store: cài Nginx và MySQL 8.0 hoặc 8.4 (MariaDB / MySQL 5.7 không dùng được).
#   2. Website → Add site: tên miền của panel, PHP = Static (thuần tĩnh).
#   3. Databases → Add database: ghi lại tên database, user, mật khẩu.
# Script sẽ: tải panel bản build sẵn (kiểm tra SHA-256) → tạo /opt/neopanel-app + file .env → service systemd
# "neopanel" → đặt reverse proxy trong mục URL rewrite của website → in tài khoản admin đầu tiên.
# Sau đó: Website → tên miền → SSL → Let's Encrypt → Force HTTPS.
#
# Chạy lại khi đã cài = mở menu quản lý (cũng là lệnh `neopanel`): trạng thái, khởi động lại, log, cập nhật,
# đặt lại mật khẩu admin, gỡ cài đặt.
#
# Không hỏi gì (chạy tự động):
#   install.sh --domain panel.example.com --db-name neopanel --db-user neopanel --db-pass 'MẬT_KHẨU' \
#              [--port 8080] [--admin-email admin@example.com] [--no-aapanel]
# --no-aapanel: VPS không có aaPanel — chỉ cài service, tự đặt reverse proxy HTTPS (Nginx/Caddy) tới 127.0.0.1:PORT.
set -euo pipefail

# NeoPanel 2.44.0 — github.com/AZZ-vopp/neopanel-install
: "${NEOPANEL_REPO:=AZZ-vopp/neopanel-install}"
: "${NEOPANEL_RELEASE_BASE:=https://github.com/$NEOPANEL_REPO/releases/latest/download}"
: "${NEOPANEL_INSTALLER:=https://raw.githubusercontent.com/$NEOPANEL_REPO/main/install.sh}"

APP=/opt/neopanel-app   # not /opt/neopanel: that is the Docker install's folder (docker-compose.yml + its .env)
UNIT=/etc/systemd/system/neopanel.service
UPD_PATH=/etc/systemd/system/neopanel-update.path       # admin → Cài đặt → "Cập nhật panel" (the panel drops a request file)
UPD_UNIT=/etc/systemd/system/neopanel-update.service    # … this root oneshot runs `neopanel web-update`
MENU=/usr/local/bin/neopanel
UPD_LOCK=/run/neopanel-update.lock                      # one update at a time (`neopanel update` and the web button)
BT=/www/server/panel
BT_MYSQL=/www/server/mysql/bin/mysql
BT_NGINX=/www/server/nginx/sbin/nginx
MARK="# managed-by: neopanel-install"

c_ok() { printf '\033[32m%s\033[0m\n' "$*"; }
c_warn() { printf '\033[33m%s\033[0m\n' "$*"; }
die() { printf '\033[31mLỖI: %s\033[0m\n' "$*" >&2; exit 1; }
step() { printf '\n\033[1m== %s\033[0m\n' "$*"; }

[[ $EUID -eq 0 ]] || die "chạy bằng root (sudo -i rồi chạy lại)"
command -v systemctl >/dev/null || die "cần Linux có systemd (Ubuntu 20.04+, Debian 11+, CentOS/Alma/Rocky 8+)"

arch() {
  case "$(uname -m)" in
    x86_64|amd64) echo amd64 ;;
    aarch64|arm64) echo arm64 ;;
    *) die "kiến trúc $(uname -m) chưa hỗ trợ (chỉ amd64 / arm64)" ;;
  esac
}

fetch() { # url file
  curl -fL --retry 3 --connect-timeout 15 -o "$2" "$1" 2>/dev/null || wget -q -O "$2" "$1" || return 1
}

sha_ok() { # dir file  (SHA256SUMS in dir)
  local want got
  want="$(awk -v f="$2" '$2 == f || $2 == "*" f {print $1}' "$1/SHA256SUMS")"
  got="$(sha256sum "$1/$2" | cut -d' ' -f1)"
  [[ -n "$want" && "$want" == "$got" ]]
}

urlenc() { # percent-encode for the DATABASE_URL user / password
  local s="$1" o="" c i
  for ((i = 0; i < ${#s}; i++)); do
    c="${s:i:1}"
    case "$c" in [a-zA-Z0-9._~-]) o+="$c" ;; *) o+="$(printf '%%%02X' "'$c")" ;; esac
  done
  printf '%s' "$o"
}

# ------------------------------------------------------------------ download + unpack a release into $1
download_release() { # dest
  local d="$1" a; a="$(arch)"
  mkdir -p "$d"
  echo "Tải từ $NEOPANEL_RELEASE_BASE"
  fetch "$NEOPANEL_RELEASE_BASE/SHA256SUMS" "$d/SHA256SUMS" || die "không tải được SHA256SUMS (VPS có ra được GitHub không?)"
  for f in "neopanel-linux-$a" neopanel-dist.tar.gz VERSION install.sh; do
    fetch "$NEOPANEL_RELEASE_BASE/$f" "$d/$f" || die "không tải được $f"
    sha_ok "$d" "$f" || die "$f sai SHA-256 — tải lại sau, hoặc báo người phát hành"
  done
  chmod 755 "$d/neopanel-linux-$a"
  mkdir -p "$d/dist"
  tar -xzf "$d/neopanel-dist.tar.gz" -C "$d/dist"
}

# ------------------------------------------------------------------ MySQL (aaPanel)
mysql_cli() { # runs the aaPanel client with the password in the environment (not on the command line)
  MYSQL_PWD="$DB_PASS" "$MYSQL_BIN" --protocol="$DB_PROTO" ${DB_SOCK:+--socket="$DB_SOCK"} ${DB_HOST:+-h "$DB_HOST" -P 3306} \
    -u "$DB_USER" -N -B "$@"
}

check_mysql_server() {
  MYSQL_BIN="$BT_MYSQL"; [[ -x "$MYSQL_BIN" ]] || MYSQL_BIN="$(command -v mysql || true)"
  [[ -n "$MYSQL_BIN" && -x "$MYSQL_BIN" ]] || die "chưa có MySQL. Vào aaPanel → App Store → cài MySQL 8.0 hoặc 8.4"
  local v; v="$("$MYSQL_BIN" --version 2>/dev/null || true)"
  if grep -qi mariadb <<<"$v"; then die "đang là MariaDB ($v). NeoPanel cần MySQL 8.0.19+ — cài MySQL 8.0 / 8.4 trong App Store"; fi
}

check_db_login() { # tries the socket first (aaPanel users are 'user'@'localhost'), then 127.0.0.1
  local sock
  for sock in /tmp/mysql.sock /www/server/data/mysql.sock /var/run/mysqld/mysqld.sock; do
    [[ -S "$sock" ]] || continue
    DB_PROTO=socket DB_SOCK="$sock" DB_HOST=""
    if mysql_cli -e "SELECT 1" "$DB_NAME" >/dev/null 2>&1; then return 0; fi
  done
  DB_PROTO=tcp DB_SOCK="" DB_HOST=127.0.0.1
  mysql_cli -e "SELECT 1" "$DB_NAME" >/dev/null 2>&1 && return 0
  die "không đăng nhập được database '$DB_NAME' bằng user '$DB_USER' (sai mật khẩu, hoặc database chưa tạo trong aaPanel → Databases)"
}

check_db_version_and_content() {
  local ver maj min pat n has
  ver="$(mysql_cli -e "SELECT VERSION()")"
  grep -qi mariadb <<<"$ver" && die "máy chủ database là MariaDB ($ver) — cần MySQL 8.0.19+"
  IFS=. read -r maj min pat <<<"${ver%%-*}"; pat="${pat%%[^0-9]*}"
  if (( maj < 8 || (maj == 8 && min == 0 && ${pat:-0} < 19) )); then
    die "MySQL $ver quá cũ — cần 8.0.19 trở lên (aaPanel → App Store → MySQL 8.0 / 8.4)"
  fi
  n="$(mysql_cli -e "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = DATABASE()" "$DB_NAME")"
  has="$(mysql_cli -e "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = DATABASE() AND table_name = 'schema_version'" "$DB_NAME")"
  if [[ "$n" != 0 && "$has" == 0 ]]; then
    die "database '$DB_NAME' đã có $n bảng của ứng dụng khác — tạo database mới, trống cho NeoPanel"
  fi
  [[ "$has" != 0 ]] && c_warn "database '$DB_NAME' đã có dữ liệu NeoPanel — giữ nguyên, panel tự nâng cấp cấu trúc"
  c_ok "MySQL $ver — OK"
}

# ------------------------------------------------------------------ nginx (aaPanel website)
site_conf() { echo "$BT/vhost/nginx/$DOMAIN.conf"; }
rewrite_file() { echo "$BT/vhost/rewrite/$DOMAIN.conf"; }

nginx_reload() {
  local n="$BT_NGINX"; [[ -x "$n" ]] || n="$(command -v nginx || true)"
  [[ -n "$n" ]] || return 1
  "$n" -t >/dev/null 2>&1 || return 1
  "$n" -s reload >/dev/null 2>&1 || /etc/init.d/nginx reload >/dev/null 2>&1 || systemctl reload nginx >/dev/null 2>&1
}

write_proxy() { # puts the reverse proxy into the website's "URL rewrite" file (aaPanel → Website → URL rewrite)
  local rw; rw="$(rewrite_file)"
  grep -q "vhost/rewrite/$DOMAIN.conf" "$(site_conf)" ||
    die "file cấu hình $(site_conf) không có dòng include URL rewrite — tạo lại website trong aaPanel (PHP: Static)"
  [[ -s "$rw" ]] && ! grep -q "$MARK" "$rw" && cp -a "$rw" "$rw.before-neopanel"
  cat >"$rw" <<NGX
$MARK — NeoPanel reverse proxy (sửa cổng ở đây nếu đổi PORT trong $APP/.env)
# Let's Encrypt của aaPanel vẫn xác minh bằng file trong thư mục website
location ^~ /.well-known/acme-challenge/ {
    root /www/wwwroot/$DOMAIN;
    allow all;
}
location ^~ / {
    proxy_pass http://127.0.0.1:$PORT;
    proxy_http_version 1.1;
    proxy_set_header Host \$host;
    proxy_set_header X-Real-IP \$remote_addr;
    proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
    proxy_set_header X-Forwarded-Proto \$scheme;
    proxy_set_header Upgrade \$http_upgrade;
    proxy_set_header Connection \$http_connection;
    proxy_buffering off;
    proxy_read_timeout 3600s;
    proxy_send_timeout 3600s;
    client_max_body_size 512m;
}
NGX
  if ! nginx_reload; then
    # aaPanel's own config may already hold an acme-challenge location: drop ours and try again
    sed -i '/^# Let.s Encrypt/,/^}/d' "$rw"
    nginx_reload || { [[ -f "$rw.before-neopanel" ]] && cp -a "$rw.before-neopanel" "$rw"; nginx_reload || true
      die "nginx -t báo lỗi sau khi thêm reverse proxy — xem: $BT_NGINX -t"; }
  fi
  c_ok "Reverse proxy: https://$DOMAIN → 127.0.0.1:$PORT (aaPanel → Website → $DOMAIN → URL rewrite)"
}

# ------------------------------------------------------------------ service
write_env() {
  local url="mysql://$(urlenc "$DB_USER"):$(urlenc "$DB_PASS")@"
  if [[ "$DB_PROTO" == socket ]]; then url+="localhost/$DB_NAME?socket=$DB_SOCK"; else url+="127.0.0.1:3306/$DB_NAME"; fi
  # umask only for this file (it used to leak into everything created after it, e.g. $APP itself at 0700)
  ( umask 077; cat >"$APP/.env" ) <<ENV
$MARK
# Cấu hình NeoPanel. Sửa xong: systemctl restart neopanel
DATABASE_URL=$url
LISTEN=127.0.0.1:$PORT
ADMIN_EMAIL=$ADMIN_EMAIL
TRUST_PROXY=$TRUST_PROXY
DIST_DIR=$APP/dist
DIST_BUILTIN=$APP/dist-image
BACKUP_DIR=$APP/data/backups
DB_MAX_CONNECTIONS=16
TZ=Asia/Ho_Chi_Minh
PANEL_DOMAIN=$DOMAIN
ENV
  chmod 600 "$APP/.env"
  ensure_env
}

# keys added after 2.10.0: appended to an existing .env on update (never rewrites what the admin set)
ensure_env() {
  local k v base="$NEOPANEL_RELEASE_BASE"
  [[ "$base" == https://* ]] || base="https://github.com/$NEOPANEL_REPO/releases/latest/download"
  for kv in "NEOPANEL_SELF_UPDATE=$APP/data/update/request" "NEOPANEL_UPDATE_STATUS=$APP/update" "PANEL_RELEASE_BASE=$base"; do
    k="${kv%%=*}"
    grep -q "^$k=" "$APP/.env" || echo "$kv" >>"$APP/.env"
  done
}

# the root helper of the web "Cập nhật panel" button
write_update_units() {
  cat >"$UPD_PATH" <<UNIT
$MARK
[Unit]
Description=NeoPanel: cập nhật khi admin bấm nút trên web

[Path]
PathExists=$APP/data/update/request
Unit=neopanel-update.service

[Install]
WantedBy=multi-user.target
UNIT
  cat >"$UPD_UNIT" <<UNIT
$MARK
[Unit]
Description=NeoPanel: cập nhật từ trang admin

[Service]
Type=oneshot
ExecStart=$MENU web-update
TimeoutStartSec=1200
UNIT
  systemctl daemon-reload
  systemctl enable --now neopanel-update.path >/dev/null 2>&1 || c_warn "không bật được neopanel-update.path (nút cập nhật trên web sẽ không chạy)"
}

write_unit() {
  cat >"$UNIT" <<UNIT
$MARK
[Unit]
Description=NeoPanel
After=network-online.target mysqld.service mysql.service
Wants=network-online.target

[Service]
User=neopanel
Group=neopanel
EnvironmentFile=$APP/.env
WorkingDirectory=$APP/data
ExecStart=$APP/bin/neopanel
Restart=always
RestartSec=3
LimitNOFILE=65535
NoNewPrivileges=true
ProtectSystem=strict
ProtectHome=true
# no PrivateTmp: aaPanel's MySQL socket is /tmp/mysql.sock (its users are 'user'@'localhost', socket only)
ReadWritePaths=$APP/data $APP/dist

[Install]
WantedBy=multi-user.target
UNIT
  systemctl daemon-reload
}

wait_up() { # port
  local i
  for i in $(seq 1 60); do
    curl -fsS "http://127.0.0.1:$1/api/site" >/dev/null 2>&1 && return 0
    sleep 1
  done
  return 1
}

install_files() { # from a downloaded release dir
  local r="$1" a; a="$(arch)"
  id neopanel >/dev/null 2>&1 || useradd --system --home-dir "$APP/data" --shell /usr/sbin/nologin neopanel 2>/dev/null ||
    useradd -r -d "$APP/data" -s /sbin/nologin neopanel
  mkdir -p "$APP/bin" "$APP/dist" "$APP/data/backups" "$APP/data/update" "$APP/update"
  # the service user must reach bin/ and data/ (.env stays 0600, read by systemd as root); update/ is root's status
  # folder for the web button (the panel only reads it), data/update/ is where the panel drops its request
  chmod 755 "$APP" "$APP/bin" "$APP/update"
  [[ -x "$APP/bin/neopanel" ]] && cp -a "$APP/bin/neopanel" "$APP/bin/neopanel.old"
  # a temp name of its own, then a rename: the running panel keeps its file, nobody sees a half-copied one
  local nb; nb="$(mktemp "$APP/bin/.neopanel.XXXXXX")"
  install -m 755 "$r/neopanel-linux-$a" "$nb" && mv -f "$nb" "$APP/bin/neopanel"
  rm -rf "$APP/dist-image.new"; mv "$r/dist" "$APP/dist-image.new"
  rm -rf "$APP/dist-image.old"; [[ -d "$APP/dist-image" ]] && mv "$APP/dist-image" "$APP/dist-image.old"
  mv "$APP/dist-image.new" "$APP/dist-image"
  install -m 644 "$r/VERSION" "$APP/VERSION"
  # the menu (`neopanel`) comes from the same release; replaced by rename, so a running copy is not disturbed
  if [[ -f "$r/install.sh" ]]; then
    local nm; nm="$(mktemp "$MENU.XXXXXX")"
    install -m 755 "$r/install.sh" "$nm" && mv -f "$nm" "$MENU"
  else install_menu; fi
  chown -R neopanel:neopanel "$APP/data" "$APP/dist"
  chmod 750 "$APP/data"
}

install_menu() {
  local self="${BASH_SOURCE[0]}"
  if [[ -f "$self" && "$self" != /dev/fd/* && "$self" != /proc/* ]]; then install -m 755 "$self" "$MENU"
  else fetch "$NEOPANEL_INSTALLER" "$MENU.new" && install -m 755 "$MENU.new" "$MENU" && rm -f "$MENU.new"; fi
}

set_panel_url() { # first install only: the public address nodes and links use (Settings → General can change it)
  mysql_cli -e "INSERT INTO settings (\`key\`, value) VALUES ('panel_url', 'https://$DOMAIN') AS e
    ON DUPLICATE KEY UPDATE value = IF(settings.value = '', e.value, settings.value)" "$DB_NAME" 2>/dev/null || true
}

first_admin() { journalctl -u neopanel --no-pager -o cat 2>/dev/null | sed 's/\x1b\[[0-9;]*m//g' | grep -o "created first admin.*" | tail -1 || true; }

# ------------------------------------------------------------------ install
ask() { # var prompt default
  local v; read -r -p "$2${3:+ [$3]}: " v </dev/tty || true
  printf -v "$1" '%s' "${v:-$3}"
}
ask_secret() { local v; read -r -s -p "$2: " v </dev/tty || true; echo; printf -v "$1" '%s' "$v"; }

free_port() {
  local p="$1"
  while ss -ltn 2>/dev/null | awk '{print $4}' | grep -qE "[:.]$p\$"; do p=$((p + 1)); done
  echo "$p"
}

do_install() {
  DOMAIN="" DB_NAME="" DB_USER="" DB_PASS="" PORT="" ADMIN_EMAIL="" NO_BT=0
  while [[ $# -gt 0 ]]; do case "$1" in
    --domain) DOMAIN="$2"; shift 2 ;;
    --db-name) DB_NAME="$2"; shift 2 ;;
    --db-user) DB_USER="$2"; shift 2 ;;
    --db-pass) DB_PASS="$2"; shift 2 ;;
    --port) PORT="$2"; shift 2 ;;
    --admin-email) ADMIN_EMAIL="$2"; shift 2 ;;
    --no-aapanel) NO_BT=1; shift ;;
    *) die "không hiểu tham số $1" ;; esac; done

  step "Kiểm tra VPS"
  echo "Kiến trúc: $(arch)"
  if [[ "$NO_BT" == 0 ]]; then
    [[ -d "$BT" ]] || die "không thấy aaPanel ($BT). Cài aaPanel trước (aapanel.com), hoặc thêm --no-aapanel"
    [[ -x "$BT_NGINX" ]] || die "chưa có Nginx. Vào aaPanel → App Store → cài Nginx"
    c_ok "aaPanel + Nginx — OK"
  fi
  check_mysql_server
  if [[ -f "$UNIT" ]] && ! grep -q "$MARK" "$UNIT"; then
    die "$UNIT đã có từ cài đặt khác (bản SQLite cũ?) — dừng lại để không ghi đè"
  fi
  [[ -e "$APP/docker-compose.yml" ]] && die "$APP là thư mục của bản Docker — dừng lại để không ghi đè"
  if [[ -e "$MENU" ]] && ! grep -q "neopanel-install" "$MENU" 2>/dev/null; then
    die "$MENU đã có (không phải của bộ cài này) — đổi tên hoặc xoá nó rồi chạy lại"
  fi
  if docker ps --format '{{.Names}}' 2>/dev/null | grep -q 'neopanel.*panel'; then
    c_warn "Đang có panel NeoPanel chạy bằng Docker — nhớ dừng nó (docker compose stop) nếu dùng cùng tên miền / database"
  fi

  step "Thông tin cài đặt"
  [[ -n "$DOMAIN" ]] || ask DOMAIN "Tên miền panel (đã thêm ở aaPanel → Website)" ""
  DOMAIN="${DOMAIN#http://}"; DOMAIN="${DOMAIN#https://}"; DOMAIN="${DOMAIN%%/*}"; DOMAIN="${DOMAIN,,}"
  [[ "$DOMAIN" =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$ ]] || die "tên miền không hợp lệ: '$DOMAIN'"
  if [[ "$NO_BT" == 0 && ! -f "$(site_conf)" ]]; then
    die "aaPanel chưa có website $DOMAIN. Vào Website → Add site → tên miền $DOMAIN, PHP: Static, rồi chạy lại"
  fi
  echo "Database (aaPanel → Databases → Add database):"
  [[ -n "$DB_NAME" ]] || ask DB_NAME "  Tên database" ""
  [[ -n "$DB_USER" ]] || ask DB_USER "  User" "$DB_NAME"
  [[ -n "$DB_PASS" ]] || ask_secret DB_PASS "  Mật khẩu"
  [[ "$DB_NAME" =~ ^[A-Za-z0-9_]{1,64}$ ]] || die "tên database chỉ gồm chữ, số, dấu _"
  [[ -n "$DB_USER" && -n "$DB_PASS" ]] || die "thiếu user / mật khẩu database"
  [[ -n "$PORT" ]] || PORT="$(free_port 8080)"
  [[ "$PORT" =~ ^[0-9]+$ ]] || die "cổng không hợp lệ: $PORT"
  [[ -n "$ADMIN_EMAIL" ]] || ADMIN_EMAIL="admin@$DOMAIN"
  TRUST_PROXY=1

  step "Kiểm tra database"
  check_db_login
  check_db_version_and_content

  step "Tải NeoPanel"
  TMPD="$(mktemp -d)"; trap 'rm -rf "$TMPD"' EXIT
  download_release "$TMPD"
  echo "Phiên bản: $(cat "$TMPD/VERSION")"

  step "Cài đặt"
  install_files "$TMPD"
  write_env
  write_unit
  write_update_units
  systemctl enable neopanel >/dev/null 2>&1
  systemctl restart neopanel
  wait_up "$PORT" || { journalctl -u neopanel --no-pager -n 30 -o cat; die "panel chưa chạy — xem log ở trên (neopanel → Xem log)"; }
  c_ok "Service neopanel đang chạy ở 127.0.0.1:$PORT"
  set_panel_url

  if [[ "$NO_BT" == 0 ]]; then
    step "Reverse proxy (aaPanel)"
    write_proxy
  fi

  step "Xong"
  local adm; adm="$(first_admin)"
  echo "Trang khách:  https://$DOMAIN/"
  echo "Trang admin:  https://$DOMAIN/admin"
  if [[ -n "$adm" ]]; then c_ok "Admin đầu tiên: ${adm#created first admin }"; echo "  (đổi mật khẩu ngay sau khi đăng nhập; chỉ hiện một lần)"; fi
  echo
  echo "Còn 1 bước trong aaPanel: Website → $DOMAIN → SSL → Let's Encrypt → Apply, rồi bật Force HTTPS."
  echo "Quản lý sau này: gõ lệnh  neopanel"
}

# ------------------------------------------------------------------ menu (installed)
load_env() { set -a; . "$APP/.env"; set +a; PORT="${LISTEN##*:}"; DOMAIN="${PANEL_DOMAIN:-}"; }

# One update at a time. Two at once (`neopanel update` over ssh while the admin pressed "Cập nhật", 2026-12-14) replaced
# each other's files half-way: the service user could not run the binary and both rolled back. The second one waits,
# then finds the new version already there.
update_lock() {
  command -v flock >/dev/null 2>&1 || return 0
  exec 9>"$UPD_LOCK"   # held until this script exits; closed (9>&-) for what it starts, so nothing else keeps it
  if ! flock -n 9; then
    echo "Đang có một lần cập nhật khác chạy (nút Cập nhật trong admin hoặc cửa sổ khác) — đợi nó xong…"
    flock -w 900 9 || die "lần cập nhật kia chạy quá 15 phút — thử lại sau"
  fi
}

do_update() {
  load_env
  update_lock
  step "Cập nhật NeoPanel"
  local old new; TMPD="$(mktemp -d)"; trap 'rm -rf "$TMPD"' EXIT
  download_release "$TMPD"
  old="$(cat "$APP/VERSION" 2>/dev/null || echo '?')"; new="$(cat "$TMPD/VERSION")"
  echo "Đang dùng $old — bản mới $new"
  if [[ "${1:-}" != --force && "$old" != "?" ]] && ! ver_gt "$new" "$old"; then c_ok "Đã là bản mới nhất"; return 0; fi
  # a rollback of an earlier update let the old binary run on the newer database; the new binary needs no such pass
  if [[ -f /etc/systemd/system/neopanel.service.d/rollback.conf ]]; then
    rm -f /etc/systemd/system/neopanel.service.d/rollback.conf; systemctl daemon-reload 9>&-
  fi
  install_files "$TMPD"
  # the new release's own script adds what that version needs (.env keys, units) before the restart
  bash "$MENU" post-update 9>&- || c_warn "post-update lỗi — tiếp tục"
  # the service runs as neopanel: it must be able to reach and run the new file
  chmod 755 "$APP" "$APP/bin" "$APP/bin/neopanel"
  runuser -u neopanel -- test -x "$APP/bin/neopanel" || c_warn "user neopanel không chạy được $APP/bin/neopanel"
  systemctl restart neopanel 9>&-
  if wait_up "$PORT"; then
    c_ok "Đã lên $new"
  else
    c_warn "Bản $new không chạy được — quay về $old"
    mv -f "$APP/bin/neopanel.old" "$APP/bin/neopanel"
    rm -rf "$APP/dist-image"; [[ -d "$APP/dist-image.old" ]] && mv "$APP/dist-image.old" "$APP/dist-image"
    echo "$old" >"$APP/VERSION"
    # the new binary may already have migrated the database: the old one refuses a newer schema unless told
    mkdir -p /etc/systemd/system/neopanel.service.d
    printf '[Service]\nEnvironment=NEOPANEL_ALLOW_NEWER_DB=1\n' >/etc/systemd/system/neopanel.service.d/rollback.conf
    systemctl daemon-reload 9>&-
    systemctl restart neopanel 9>&-
    wait_up "$PORT" && c_ok "Đã quay về $old" || die "panel vẫn chưa chạy — xem log: journalctl -u neopanel -n 50"
    return 1
  fi
}

ver_gt() { [[ "$1" != "$2" && "$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -1)" == "$1" ]]; } # $1 newer than $2

do_post_update() { load_env; ensure_env; write_update_units; }

web_status() { # state from to started finished — status.json for the admin page (written by rename)
  printf '{"state":"%s","from":"%s","to":"%s","started":%s,"finished":%s}\n' "$1" "$2" "$3" "$4" "$5" >"$APP/update/status.json.tmp"
  mv -f "$APP/update/status.json.tmp" "$APP/update/status.json"
}

# run by neopanel-update.service (root) when the panel dropped data/update/request
do_web_update() {
  local req="$APP/data/update/request" from to started rc=0 st
  [[ -e "$req" || -L "$req" ]] || return 0
  rm -f "$req"
  mkdir -p "$APP/update"; chmod 755 "$APP/update"
  from="$(cat "$APP/VERSION" 2>/dev/null || echo '?')"; started="$(date +%s)"
  web_status running "$from" "" "$started" 0
  # a separate process: errexit stays on inside it (it would not in a subshell on the left of ||)
  bash "$MENU" update >"$APP/update/log.txt" 2>&1 || rc=$?
  to="$(cat "$APP/VERSION" 2>/dev/null || echo '?')"
  if [[ $rc != 0 ]]; then st=failed; elif [[ "$from" == "$to" ]]; then st=latest; else st=ok; fi
  web_status "$st" "$from" "$to" "$started" "$(date +%s)"
}

do_admin_pw() {
  load_env
  local email pw
  ask email "Email admin" "${ADMIN_EMAIL:-}"
  pw="$(head -c 18 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c 16)"
  [[ "$email" == *@* ]] || die "email không hợp lệ"
  # load_env exported the settings; runuser keeps the environment (the .env file itself is readable by root only)
  ( cd "$APP/data" && runuser -u neopanel -- "$APP/bin/neopanel" admin "$email" "$pw" ) >/dev/null ||
    die "không đặt được mật khẩu"
  c_ok "Mật khẩu mới của $email: $pw"
}

do_uninstall() {
  load_env
  c_warn "Gỡ NeoPanel: dừng service, xoá $APP (file chạy, cấu hình, bản sao lưu trong $APP/data/backups)."
  c_warn "Database trong aaPanel GIỮ NGUYÊN — tự xoá ở aaPanel → Databases nếu không cần."
  local ok; ask ok "Gõ GO để gỡ" ""
  [[ "$ok" == GO ]] || { echo "Huỷ"; return 0; }
  systemctl disable --now neopanel neopanel-update.path >/dev/null 2>&1 || true
  rm -f "$UNIT" "$UPD_PATH" "$UPD_UNIT"; systemctl daemon-reload
  if [[ -n "${DOMAIN:-}" && -f "$BT/vhost/rewrite/$DOMAIN.conf" ]] && grep -q "$MARK" "$BT/vhost/rewrite/$DOMAIN.conf"; then
    if [[ -f "$BT/vhost/rewrite/$DOMAIN.conf.before-neopanel" ]]; then mv -f "$BT/vhost/rewrite/$DOMAIN.conf.before-neopanel" "$BT/vhost/rewrite/$DOMAIN.conf"
    else : >"$BT/vhost/rewrite/$DOMAIN.conf"; fi
    nginx_reload || true
  fi
  rm -rf "$APP"
  rm -f "$MENU"
  c_ok "Đã gỡ NeoPanel"
}

menu() {
  local v; v="$(cat "$APP/VERSION" 2>/dev/null || echo '?')"
  while true; do
    echo
    echo "NeoPanel $v — $(systemctl is-active neopanel 2>/dev/null)"
    echo " 1) Trạng thái         2) Khởi động lại     3) Xem log (Ctrl+C để thoát)"
    echo " 4) Cập nhật           5) Đặt lại mật khẩu admin"
    echo " 6) Dừng               7) Chạy              8) Gỡ cài đặt         0) Thoát"
    local c; read -r -p "Chọn: " c </dev/tty || exit 0
    case "$c" in
      1) systemctl status neopanel --no-pager -l | head -15 ;;
      2) systemctl restart neopanel && c_ok "Đã khởi động lại" ;;
      3) journalctl -u neopanel -f -o cat ;;
      4) do_update ;;
      5) do_admin_pw ;;
      6) systemctl stop neopanel && c_ok "Đã dừng" ;;
      7) systemctl start neopanel && c_ok "Đã chạy" ;;
      8) do_uninstall; exit 0 ;;
      0|q) exit 0 ;;
    esac
  done
}

case "${1:-}" in
  update) do_update "${2:-}" ;;
  web-update) do_web_update ;;
  post-update) do_post_update ;;
  admin-password) do_admin_pw ;;
  uninstall) do_uninstall ;;
  status) systemctl status neopanel --no-pager -l ;;
  restart) systemctl restart neopanel ;;
  log|logs) journalctl -u neopanel -f -o cat ;;
  install) shift; do_install "$@" ;;
  "") if [[ -f "$UNIT" && -f "$APP/.env" ]]; then menu; else do_install; fi ;;
  --*) if [[ -f "$UNIT" && -f "$APP/.env" ]]; then die "đã cài rồi — gõ neopanel để mở menu"; else do_install "$@"; fi ;;
  *) die "không hiểu '$1' (dùng: neopanel [update|admin-password|status|restart|log|uninstall])" ;;
esac
