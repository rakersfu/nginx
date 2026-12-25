#!/usr/bin/env bash
# --------------------------------------------------------------
# Nginx 独立安装脚本(不下载 conf 压缩包,兼容 systemd 与容器/WSL)
#  - 下载 nginx 二进制
#  - 单独下载 mime.types + touch 创建 proxy_params* 占位
#  - 生成 nginx.conf(若已存在则先备份,不覆盖)
#  - 有 systemd:创建 service 并启动
#  - 无 systemd:直接后台启动 nginx 进程
#
# 使用方式:
#  chmod +x ./install-nginx-standalone.sh
#  ./install-nginx-standalone.sh
#
# 验证:
#  /usr/local/sbin/nginx -v
#  - systemd 环境:systemctl status nginx.service
#  - 容器/WSL:    cat /opt/nginx/logs/nginx.pid
# --------------------------------------------------------------

set -euo pipefail
IFS=$'\n\t'

# ==================== 变量 ====================
RELEASE_URL="https://gitee.com/rakerose/gist/releases/download/v1.30.7/nginx"
MIME_TYPES_URL="https://gitee.com/rakerose/gist/releases/download/1.0/mime.types"

WORK_DIR="/tmp/nginx_install_$$"
BIN_TARGET="/usr/local/sbin/nginx"
COMPILER_PREFIX="/opt/nginx"
CONF_DIR="/opt/nginx/conf"
LOG_DIR="/opt/nginx/logs"
SSL_DIR="/opt/nginx/ssl"
HTML_DIR="/opt/navpage"
SERVICE_FILE="/etc/systemd/system/nginx.service"

# ==================== 辅助函数 ====================
log_info()  { echo -e "\e[32m[+] $*\e[0m"; }
log_warn()  { echo -e "\e[33m[!] $*\e[0m"; }
log_error() { echo -e "\e[31m[-] $*\e[0m" >&2; exit 1; }

require_root() {
    if [[ "$EUID" -ne 0 ]]; then
        log_error "请使用 root 或 sudo 执行此脚本"
    fi
}

systemd_available() {
    # 容器/WSL 里 systemctl 命令可能存在,但 PID1 不是 systemd
    command -v systemctl >/dev/null 2>&1 || return 1
    [[ -d /run/systemd/system ]] || return 1
    return 0
}

stop_running_nginx() {
    # 无 systemd 环境下,通过 pid 文件优雅停止已运行的 nginx
    if [[ -f "${LOG_DIR}/nginx.pid" ]]; then
        local pid
        pid="$(cat "${LOG_DIR}/nginx.pid" 2>/dev/null || true)"
        if [[ -n "${pid}" ]] && kill -0 "${pid}" 2>/dev/null; then
            "${BIN_TARGET}" -s quit -c "${CONF_DIR}/nginx.conf" 2>/dev/null || true
            sleep 1
        fi
        rm -f "${LOG_DIR}/nginx.pid"
    fi
}

clean_up_old() {
    log_info "清理旧安装..."
    if systemd_available; then
        systemctl stop nginx 2>/dev/null || true
        systemctl disable nginx 2>/dev/null || true
        rm -f "${SERVICE_FILE}"
        systemctl daemon-reload
    else
        stop_running_nginx
        rm -f "${SERVICE_FILE}"
    fi

    if [[ -f "${BIN_TARGET}" ]]; then
        rm -f "${BIN_TARGET}"
    fi
    rm -f /usr/local/bin/nginx
}

download_nginx() {
    log_info "创建临时目录 ${WORK_DIR}"
    rm -rf "${WORK_DIR}"
    mkdir -p "${WORK_DIR}"

    log_info "下载 nginx 二进制"
    if ! curl -L -f -o "${WORK_DIR}/nginx" "${RELEASE_URL}"; then
        log_error "下载失败,请检查 URL:${RELEASE_URL}"
    fi

    log_info "校验二进制文件类型"
    local file_type
    file_type="$(file -b "${WORK_DIR}/nginx" 2>/dev/null || echo unknown)"
    if ! echo "${file_type}" | grep -q "ELF"; then
        log_error "下载的文件不是 ELF 二进制。检测到:${file_type}"
    fi
}

install_nginx() {
    log_info "安装二进制到 ${BIN_TARGET}"
    cp "${WORK_DIR}/nginx" "${BIN_TARGET}"
    chmod 0755 "${BIN_TARGET}"

    if ! "${BIN_TARGET}" -v; then
        log_error "二进制安装成功但无法执行,缺少动态库依赖。请运行: ldd ${BIN_TARGET} 查看缺失的 .so"
    fi
    log_info "二进制验证通过"
}

prepare_dirs() {
    log_info "创建所需目录"
    mkdir -p "${CONF_DIR}" "${LOG_DIR}" "${SSL_DIR}" "${HTML_DIR}"
    touch "${LOG_DIR}/access.log" "${LOG_DIR}/error.log"
}

download_config_assets() {
    log_info "下载 mime.types"
    if ! curl -L -f -o "${CONF_DIR}/mime.types" "${MIME_TYPES_URL}"; then
        log_warn "从 Gitee 下载 mime.types 失败,尝试系统回退"
        if [[ -f /etc/nginx/mime.types ]]; then
            cp /etc/nginx/mime.types "${CONF_DIR}/mime.types"
        else
            log_warn "使用最小 mime.types 模板"
            cat > "${CONF_DIR}/mime.types" <<'EOF'
types {
    text/html html htm;
    application/octet-stream null;
}
EOF
        fi
    fi

    # 创建空的 proxy_params 占位文件,防止配置报错
    log_info "创建 proxy_params 占位文件"
    touch "${CONF_DIR}/proxy_params"
    touch "${CONF_DIR}/proxy_params1"
    touch "${CONF_DIR}/proxy_params2"
}

create_default_pages() {
    log_info "在 ${HTML_DIR} 创建默认静态页面"
    echo "<h1>Welcome to Nginx @ $(hostname)</h1>" > "${HTML_DIR}/index.html"
    echo "404 Not Found" > "${HTML_DIR}/404.html"
    echo "50x Server Error" > "${HTML_DIR}/50x.html"
}

generate_nginx_conf() {
    local cfg="${CONF_DIR}/nginx.conf"
    if [[ -f "${cfg}" ]]; then
        local backup="${cfg}.bak.$(date +%Y%m%d%H%M%S)"
        log_warn "检测到现有 nginx.conf:${cfg}"
        log_info "备份到 ${backup}"
        cp -a "${cfg}" "${backup}"
    fi

    log_info "生成 nginx.conf"
    cat > "${cfg}" <<EOF
# Nginx Configuration
# Binary Location: ${BIN_TARGET}
# Config Dir: ${CONF_DIR}

worker_processes auto;

pid ${LOG_DIR}/nginx.pid;
error_log ${LOG_DIR}/error.log warn;

events {
    worker_connections 1024;
}

http {
    include ${CONF_DIR}/mime.types;
    default_type application/octet-stream;

    log_format main '\$remote_addr - \$remote_user [\$time_local] "\$request" '
                    '\$status \$body_bytes_sent "\$http_referer" '
                    '"\$http_user_agent" "\$http_x_forwarded_for"';

    access_log ${LOG_DIR}/access.log main;

    sendfile on;
    tcp_nopush on;
    keepalive_timeout 65;
    server_tokens off;

    gzip on;
    gzip_types text/plain text/css application/json application/javascript text/xml application/xml text/javascript;

    server {
        listen 80;
        server_name _;

        root ${HTML_DIR};
        index index.html index.htm;

        location / {
            try_files \$uri \$uri/ /index.html;
        }

        error_page 404 /404.html;
        error_page 500 502 503 504 /50x.html;

        location = /404.html {
            root ${HTML_DIR};
        }
        location = /50x.html {
            root ${HTML_DIR};
        }
    }
}
EOF
    chmod 644 "${cfg}"
}

validate_conf() {
    log_info "校验 nginx 配置"
    if ! "${BIN_TARGET}" -t -c "${CONF_DIR}/nginx.conf"; then
        "${BIN_TARGET}" -t -c "${CONF_DIR}/nginx.conf" 2>&1 || true
        log_error "nginx 配置校验失败。"
    fi
    log_info "配置校验通过"
}

start_or_daemonize_nginx() {
    if systemd_available; then
        log_info "检测到 systemd,创建 service 并启动"
        cat > "${SERVICE_FILE}" <<EOF
[Unit]
Description=Nginx Web Server
After=network.target

[Service]
Type=forking
PIDFile=${LOG_DIR}/nginx.pid
ExecStart=${BIN_TARGET} -c ${CONF_DIR}/nginx.conf
ExecReload=${BIN_TARGET} -s reload
ExecStop=${BIN_TARGET} -s quit
Restart=always
RestartSec=5
LimitNOFILE=65536

[Install]
WantedBy=multi-user.target
EOF

        systemctl daemon-reload
        systemctl enable nginx
        systemctl restart nginx
        sleep 2

        if systemctl is-active --quiet nginx; then
            log_info "nginx 服务启动成功"
        else
            journalctl -u nginx -n 20 --no-pager || true
            log_error "nginx 服务未成功启动。"
        fi
    else
        log_warn "当前环境无 systemd(容器/WSL 等),将直接后台启动 nginx"
        stop_running_nginx
        "${BIN_TARGET}" -c "${CONF_DIR}/nginx.conf" &
        sleep 1

        if [[ -f "${LOG_DIR}/nginx.pid" ]] && kill -0 "$(cat "${LOG_DIR}/nginx.pid")" 2>/dev/null; then
            log_info "nginx 已后台启动 (PID: $(cat "${LOG_DIR}/nginx.pid"))"
        else
            log_error "nginx 启动失败,请检查 ${LOG_DIR}/error.log"
        fi
    fi
}

cleanup() {
    log_info "清理临时目录 ${WORK_DIR}"
    rm -rf "${WORK_DIR}"
}

# ==================== 主流程 ====================
require_root
clean_up_old
download_nginx
install_nginx
prepare_dirs
download_config_assets
create_default_pages
generate_nginx_conf
validate_conf
start_or_daemonize_nginx
cleanup

log_info "安装完成"
log_info "二进制位置:${BIN_TARGET}"
log_info "配置文件:${CONF_DIR}/nginx.conf"
log_info "静态目录:${HTML_DIR}"
if systemd_available; then
    log_info "服务状态:systemctl status nginx.service"
else
    log_info "进程 PID:cat ${LOG_DIR}/nginx.pid"
fi
