#!/bin/bash
set -e

# ==========================================
# Configuration
# ==========================================
# 二进制文件安装位置 (系统默认目录)
BIN_TARGET="/usr/local/sbin/nginx"
# 编译时的 prefix (用于参考，但不强制二进制在这里)
COMPILER_PREFIX="/opt/nginx"
# 配置文件目录 (你的要求)
CONF_DIR="/opt/nginx/conf"
# 日志目录 (你的要求)
LOG_DIR="/opt/nginx/logs"
# SSL证书目录 (你的要求)
SSL_DIR="/opt/nginx/ssl"
# 静态网站目录 (你的要求)
HTML_DIR="/opt/navpage"

# Gitee 下载地址 (单个二进制文件)
RELEASE_URL="https://gitee.com/rakerose/gist/releases/download/v1.30.7/nginx"
MIME_TYPES_URL="https://gitee.com/rakerose/gist/releases/download/1.0/mime.types"
SERVICE_FILE="/etc/systemd/system/nginx.service"

# 临时工作目录
WORK_DIR="/tmp/nginx_install_$$"

# 颜色定义
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

log_info()  { echo -e "${GREEN}[INFO]${NC} $1"; }
log_warn()  { echo -e "${YELLOW}[WARN]${NC} $1"; }
log_error() { echo -e "${RED}[ERROR]${NC} $1" >&2; }

# Check root
if [ "$EUID" -ne 0 ]; then 
   log_error "This script must be run as root ❌"
   exit 1
fi

# -------------------------------
# 1. Clean up old installation
# -------------------------------
log_info "Cleaning up old installation..."
systemctl stop nginx 2>/dev/null || true
systemctl disable nginx 2>/dev/null || true
rm -f "$SERVICE_FILE"
systemctl daemon-reload

# 移除旧的二进制文件和软链接
if [ -f "$BIN_TARGET" ]; then
    rm -f "$BIN_TARGET"
fi
# 清理可能存在的 /usr/local/nginx 目录 (如果之前误装过)
# 注意：这里不删除 /opt/nginx，因为配置文件要放在那
rm -f /usr/local/bin/nginx

# -------------------------------
# 2. Download Nginx Binary
# -------------------------------
log_info "Downloading Nginx binary from Gitee..."
rm -rf "$WORK_DIR"
mkdir -p "$WORK_DIR"

if ! curl -L -o "$WORK_DIR/nginx" "$RELEASE_URL"; then
    log_error "Download failed. Check URL: $RELEASE_URL"
    exit 1
fi

log_info "Download completed. Verifying file type..."
file_type=$(file -b "$WORK_DIR/nginx")

# 确保是 ELF 二进制文件
if ! echo "$file_type" | grep -q "ELF"; then
    log_error "Downloaded file is not an ELF binary. Detected: $file_type"
    exit 1
fi

# -------------------------------
# 3. Install Binary to System Directory
# -------------------------------
log_info "Installing binary to $BIN_TARGET..."
cp "$WORK_DIR/nginx" "$BIN_TARGET"
chmod 0755 "$BIN_TARGET"

# 验证二进制可执行
if ! "$BIN_TARGET" -v; then
    log_error "Binary installed but execution check failed. Check dependencies (libpcre, libc)."
    ldd "$BIN_TARGET" || true
    exit 1
fi
log_info "Binary verification passed."

# -------------------------------
# 4. Prepare Directories
# -------------------------------
log_info "Creating required directories..."
mkdir -p "$CONF_DIR" "$LOG_DIR" "$SSL_DIR" "$HTML_DIR"
touch "$LOG_DIR/access.log" "$LOG_DIR/error.log"

# -------------------------------
# 5. Download Config Assets
# -------------------------------
log_info "Downloading mime.types..."
if ! curl -L -o "$CONF_DIR/mime.types" "$MIME_TYPES_URL"; then
    log_warn "Failed to download mime.types from Gitee. Using system fallback or minimal template."
    # 尝试系统默认
    if [ -f /etc/nginx/mime.types ]; then
        cp /etc/nginx/mime.types "$CONF_DIR/mime.types"
    else
        echo "types {\n text/html html htm;\n application/octet-stream null;\n}" > "$CONF_DIR/mime.types"
    fi
fi

# 创建空的 proxy_params 占位文件，防止配置报错（如果你不需要反向代理，可以忽略）
touch "$CONF_DIR/proxy_params"
touch "$CONF_DIR/proxy_params1"
touch "$CONF_DIR/proxy_params2"

# -------------------------------
# 6. Generate Nginx Configuration
# -------------------------------
log_info "Generating nginx.conf..."
cat > "$CONF_DIR/nginx.conf" <<EOF
# Nginx Configuration
# Binary Location: $BIN_TARGET
# Config Dir: $CONF_DIR

worker_processes auto;

# 必须使用绝对路径，且与目录结构一致
pid $LOG_DIR/nginx.pid;
error_log $LOG_DIR/error.log warn;

events {
    worker_connections 1024;
}

http {
    include $CONF_DIR/mime.types;
    default_type application/octet-stream;

    log_format main '$remote_addr - $remote_user [$time_local] "$request" '
                    '$status $body_bytes_sent "$http_referer" '
                    '"$http_user_agent" "$http_x_forwarded_for"';

    access_log $LOG_DIR/access.log main;

    sendfile on;
    tcp_nopush on;
    keepalive_timeout 65;
    server_tokens off;

    gzip on;
    gzip_types text/plain text/css application/json application/javascript text/xml application/xml text/javascript;

    # 静态网站根目录
    server {
        listen 80;
        server_name _;

        root $HTML_DIR;
        index index.html index.htm;

        location / {
            try_files \$uri \$uri/ /index.html;
        }

        error_page 404 /404.html;
        error_page 500 502 503 504 /50x.html;

        location = /404.html {
            root $HTML_DIR;
        }
        location = /50x.html {
            root $HTML_DIR;
        }
    }
}
EOF

# 创建默认静态页面
log_info "Creating default static pages in $HTML_DIR..."
echo "<h1>Welcome to Nginx @ $(hostname)</h1>" > "$HTML_DIR/index.html"
echo "404 Not Found" > "$HTML_DIR/404.html"
echo "50x Server Error" > "$HTML_DIR/50x.html"

# -------------------------------
# 7. Validate Configuration
# -------------------------------
log_info "Validating configuration..."
# 使用安装的二进制文件测试配置
if ! "$BIN_TARGET" -t -c "$CONF_DIR/nginx.conf"; then
    log_error "Nginx configuration test failed!"
    log_error "Running test manually to see error details..."
    "$BIN_TARGET" -t -c "$CONF_DIR/nginx.conf" 2>&1 || true
    exit 1
fi
log_info "Configuration is valid."

# -------------------------------
# 8. Create Systemd Service
# -------------------------------
log_info "Creating systemd service file..."
cat > "$SERVICE_FILE" <<EOF
[Unit]
Description=Nginx Web Server
After=network.target

[Service]
Type=forking
# PID文件路径必须与nginx.conf中的pid指令一致
PIDFile=$LOG_DIR/nginx.pid
# ExecStart 必须指定配置文件，因为二进制不在默认 /etc/nginx 下
ExecStart=$BIN_TARGET -c $CONF_DIR/nginx.conf
ExecReload=$BIN_TARGET -s reload
ExecStop=$BIN_TARGET -s quit
Restart=always
RestartSec=5
LimitNOFILE=65536

[Install]
WantedBy=multi-user.target
EOF

log_info "Reloading systemd daemon..."
systemctl daemon-reload

log_info "Enabling and starting Nginx service..."
systemctl enable nginx
systemctl restart nginx

# -------------------------------
# 9. Verify
# -------------------------------
sleep 2
if systemctl is-active --quiet nginx; then
    log_info "✅ Nginx is running successfully."
    log_info "  Binary: $BIN_TARGET"
    log_info "  Config: $CONF_DIR/nginx.conf"
    log_info "  Static: $HTML_DIR"
else
    log_warn "⚠️ Nginx service failed to start or is not active."
    log_warn "Please check journal logs:"
    journalctl -u nginx -n 20 --no-pager || true
    exit 1
fi

# -------------------------------
# 10. Cleanup
# -------------------------------
rm -rf "$WORK_DIR"
log_info "Installation completed successfully."
