#!/usr/bin/env bash
# =============================================================================
# Bitwarden / Vaultwarden 一键部署脚本
# 支持系统: Ubuntu 22.04 / 24.04 / Debian 12
# 支持方案: Vaultwarden (推荐) | Bitwarden Lite (官方)
# 反向代理: Caddy (自动 HTTPS，推荐) | Nginx + Certbot
# 作者整理: 2026-06-16
# =============================================================================

set -euo pipefail

# ─── 颜色 & 日志 ─────────────────────────────────────────────────────────────
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
BLUE='\033[0;34m'; CYAN='\033[0;36m'; BOLD='\033[1m'; NC='\033[0m'

info()    { echo -e "${BLUE}[INFO]${NC} $*"; }
success() { echo -e "${GREEN}[OK]${NC}   $*"; }
warn()    { echo -e "${YELLOW}[WARN]${NC} $*"; }
err()     { echo -e "${RED}[ERROR]${NC} $*" >&2; exit 1; }
step()    { echo -e "\n${BOLD}${CYAN}▶ $*${NC}"; }
banner()  {
  echo -e "${BOLD}${CYAN}"
  echo "╔══════════════════════════════════════════════════════════════╗"
  echo "║         Bitwarden / Vaultwarden 一键部署脚本                ║"
  echo "║     方案: Vaultwarden (推荐) | Bitwarden Lite (官方)        ║"
  echo "║     反代: Caddy (自动 HTTPS) | Nginx + Certbot               ║"
  echo "╚══════════════════════════════════════════════════════════════╝"
  echo -e "${NC}"
}

# ─── 全局变量 ─────────────────────────────────────────────────────────────────
DEPLOY_METHOD=""
PROXY_METHOD=""
DOMAIN=""
VW_DIR="$HOME/vaultwarden"
BW_DIR="$HOME/bitwarden-lite"
CADDY_DIR="$HOME/caddy"
OS_ID=""

# ─── 预检 ─────────────────────────────────────────────────────────────────────
preflight() {
  step "预检环境"

  [[ "$EUID" -ne 0 ]] && err "请用 root 运行: sudo bash $0"

  if [[ -f /etc/os-release ]]; then
    . /etc/os-release
    OS_ID="$ID"
  fi
  [[ "$OS_ID" =~ ^(ubuntu|debian)$ ]] || err "仅支持 Ubuntu 22.04/24.04 或 Debian 12"

  success "操作系统: $PRETTY_NAME"
  success "架构: $(uname -m)"
}

# ─── 安装 Docker ──────────────────────────────────────────────────────────────
install_docker() {
  step "检查 / 安装 Docker"

  if command -v docker &>/dev/null; then
    DOCKER_VER=$(docker --version)
    success "Docker 已安装: $DOCKER_VER"
    return
  fi

  info "安装 Docker (官方源)..."
  apt-get update -qq
  apt-get install -y -qq ca-certificates curl gnupg lsb-release

  install -m 0755 -d /etc/apt/keyrings
  curl -fsSL "https://download.docker.com/linux/${OS_ID}/gpg" \
    | gpg --dearmor -o /etc/apt/keyrings/docker.gpg
  chmod a+r /etc/apt/keyrings/docker.gpg

  echo \
    "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] \
    https://download.docker.com/linux/${OS_ID} \
    $(lsb_release -cs) stable" \
    | tee /etc/apt/sources.list.d/docker.list > /dev/null

  apt-get update -qq
  apt-get install -y -qq docker-ce docker-ce-cli containerd.io docker-compose-plugin

  systemctl enable --now docker
  success "Docker 安装完成: $(docker --version)"
}

# ─── 主菜单 ───────────────────────────────────────────────────────────────────
main_menu() {
  echo ""
  echo -e "${BOLD}选择部署方案:${NC}"
  echo "  1) Vaultwarden  — 轻量 Rust 实现，256MB 内存即可跑，推荐个人/家庭"
  echo "  2) Bitwarden Lite — 官方单容器版 (2025.12 GA)，需要到官网申请 ID/Key"
  echo ""
  read -rp "请输入选项 [1/2]: " DEPLOY_CHOICE

  case "$DEPLOY_CHOICE" in
    1) DEPLOY_METHOD="vaultwarden" ;;
    2) DEPLOY_METHOD="bitwarden-lite" ;;
    *) err "无效选项，请输入 1 或 2" ;;
  esac

  echo ""
  echo -e "${BOLD}选择反向代理:${NC}"
  echo "  1) Caddy   — 自动申请/续期 Let's Encrypt 证书，零配置推荐"
  echo "  2) Nginx   — 配合 Certbot，适合已有 Nginx 的场景"
  echo ""
  read -rp "请输入选项 [1/2]: " PROXY_CHOICE

  case "$PROXY_CHOICE" in
    1) PROXY_METHOD="caddy" ;;
    2) PROXY_METHOD="nginx" ;;
    *) err "无效选项，请输入 1 或 2" ;;
  esac
}

# ─── 收集用户输入 ─────────────────────────────────────────────────────────────
collect_inputs() {
  step "收集配置信息"

  echo ""
  read -rp "域名 (如 vault.example.com): " DOMAIN
  [[ -z "$DOMAIN" ]] && err "域名不能为空"
  [[ "$DOMAIN" =~ ^https?:// ]] && DOMAIN="${DOMAIN#http*://}"

  read -rp "Admin 管理后台密码 (强烈建议设置): " ADMIN_PASS
  echo ""

  read -rp "时区 (默认 Asia/Shanghai，直接回车跳过): " TZ_INPUT
  TZ_INPUT="${TZ_INPUT:-Asia/Shanghai}"

  echo ""
  echo -e "${YELLOW}SMTP 邮件配置 (可选，用于邀请/告警通知，回车跳过):${NC}"
  read -rp "  SMTP 服务器 (如 smtp.qq.com): " SMTP_HOST
  if [[ -n "$SMTP_HOST" ]]; then
    read -rp "  SMTP 端口 (默认 587): " SMTP_PORT
    SMTP_PORT="${SMTP_PORT:-587}"
    read -rp "  发件邮箱: " SMTP_FROM
    read -rp "  SMTP 用户名: " SMTP_USER
    read -rsp "  SMTP 密码/授权码: " SMTP_PASS
    echo ""
  fi

  if [[ "$DEPLOY_METHOD" == "bitwarden-lite" ]]; then
    echo ""
    warn "Bitwarden Lite 需要到 https://bitwarden.com/host 申请 Installation ID 和 Key"
    read -rp "  Installation ID: " BW_INSTALL_ID
    read -rp "  Installation Key: " BW_INSTALL_KEY
    [[ -z "$BW_INSTALL_ID" || -z "$BW_INSTALL_KEY" ]] && err "Bitwarden Lite 必须提供 Installation ID 和 Key"

    read -rp "  数据库密码: " DB_PASS
    [[ -z "$DB_PASS" ]] && err "数据库密码不能为空"
  fi
}

# ─── 生成 Argon2 Admin Token ─────────────────────────────────────────────────
generate_admin_token() {
  if [[ -z "$ADMIN_PASS" ]]; then
    ADMIN_TOKEN_HASH=""
    return
  fi

  info "生成 Argon2 Admin Token..."

  if ! command -v argon2 &>/dev/null; then
    apt-get install -y -qq argon2
  fi

  SALT=$(openssl rand -base64 16)
  ADMIN_TOKEN_HASH=$(echo -n "$ADMIN_PASS" | argon2 "$SALT" -e -id -k 65536 -t 3 -p 4)
  success "Admin Token 生成完成"
}

# ─── 部署 Vaultwarden ─────────────────────────────────────────────────────────
deploy_vaultwarden() {
  step "部署 Vaultwarden"

  mkdir -p "$VW_DIR/vw-data"
  cd "$VW_DIR"

  # 根据代理方案决定端口暴露策略
  if [[ "$PROXY_METHOD" == "caddy" ]]; then
    NETWORK_SECTION='    networks:
      - proxy'
    PORTS_SECTION=""
  else
    NETWORK_SECTION=""
    PORTS_SECTION='    ports:
      - "127.0.0.1:8080:80"'
  fi

  # 构建 ADMIN_TOKEN 行
  if [[ -n "${ADMIN_TOKEN_HASH:-}" ]]; then
    # 转义 docker-compose.yml 中 $ 为 $$
    ESCAPED_HASH="${ADMIN_TOKEN_HASH//\$/\$\$}"
    ADMIN_TOKEN_LINE="      ADMIN_TOKEN: '${ESCAPED_HASH}'"
  else
    ADMIN_TOKEN_LINE="      # ADMIN_TOKEN: ''  # 未设置，/admin 后台不可访问"
  fi

  # 构建 SMTP 配置行
  if [[ -n "${SMTP_HOST:-}" ]]; then
    SMTP_SECTION="
      # SMTP
      SMTP_HOST: \"${SMTP_HOST}\"
      SMTP_FROM: \"${SMTP_FROM:-noreply@${DOMAIN}}\"
      SMTP_PORT: \"${SMTP_PORT:-587}\"
      SMTP_SECURITY: \"starttls\"
      SMTP_USERNAME: \"${SMTP_USER:-}\"
      SMTP_PASSWORD: \"${SMTP_PASS:-}\""
  else
    SMTP_SECTION="
      # SMTP_HOST: \"smtp.example.com\"   # 取消注释并填写后生效
      # SMTP_FROM: \"vault@example.com\"
      # SMTP_PORT: \"587\"
      # SMTP_SECURITY: \"starttls\"
      # SMTP_USERNAME: \"user@example.com\"
      # SMTP_PASSWORD: \"your_password\""
  fi

  # 写入 docker-compose.yml
  cat > "$VW_DIR/docker-compose.yml" <<EOF
---
services:
  vaultwarden:
    image: vaultwarden/server:latest
    container_name: vaultwarden
    restart: always
    environment:
      DOMAIN: "https://${DOMAIN}"
      SIGNUPS_ALLOWED: "true"          # 注册完自己账号后改为 false
      INVITATIONS_ALLOWED: "true"
      SHOW_PASSWORD_HINT: "false"
${ADMIN_TOKEN_LINE}
      LOG_FILE: "/data/vaultwarden.log"
      LOG_LEVEL: "warn"
      EXTENDED_LOGGING: "true"
      WEBSOCKET_ENABLED: "true"
      TZ: "${TZ_INPUT}"
      ICON_BLACKLIST_NON_GLOBAL_IPS: "true"${SMTP_SECTION}
    volumes:
      - ./vw-data:/data
      - /etc/localtime:/etc/localtime:ro
${PORTS_SECTION:-}${NETWORK_SECTION}

EOF

  if [[ "$PROXY_METHOD" == "caddy" ]]; then
    cat >> "$VW_DIR/docker-compose.yml" <<EOF
networks:
  proxy:
    external: true
EOF
  fi

  success "Vaultwarden docker-compose.yml 生成完成: $VW_DIR/docker-compose.yml"
}

# ─── 部署 Bitwarden Lite ──────────────────────────────────────────────────────
deploy_bitwarden_lite() {
  step "部署 Bitwarden Lite (官方)"

  mkdir -p "$BW_DIR"
  cd "$BW_DIR"

  # 写入 settings.env
  cat > "$BW_DIR/settings.env" <<EOF
# Bitwarden Lite 配置文件
# 官方文档: https://bitwarden.com/help/install-and-deploy-lite/

# ── 必填 ──────────────────────────────────────────────────────────────────────
BW_DOMAIN=${DOMAIN}
BW_INSTALLATION_ID=${BW_INSTALL_ID}
BW_INSTALLATION_KEY=${BW_INSTALL_KEY}

# ── 数据库 (SQLite，最简单) ───────────────────────────────────────────────────
BW_DB_PROVIDER=sqlite
# 如果使用 MariaDB/MySQL，注释上面，取消注释下面:
# BW_DB_PROVIDER=mysql
# BW_DB_SERVER=db
# BW_DB_DATABASE=bitwarden_vault
# BW_DB_USERNAME=bitwarden
# BW_DB_PASSWORD=${DB_PASS:-change_me}

# ── 可选服务 ──────────────────────────────────────────────────────────────────
BW_ENABLE_ADMIN=true
BW_ENABLE_API=true
BW_ENABLE_NOTIFICATIONS=true
BW_ENABLE_ICONS=true
BW_ENABLE_EVENTS=false
BW_ENABLE_SSO=false
BW_ENABLE_SCIM=false

# ── SSL (如果自己处理 SSL 就保持 false，让反代处理) ──────────────────────────
BW_ENABLE_SSL=false

# ── SMTP (可选) ───────────────────────────────────────────────────────────────
# globalSettings__mail__replyToEmail=noreply@${DOMAIN}
# globalSettings__mail__smtp__host=smtp.example.com
# globalSettings__mail__smtp__port=587
# globalSettings__mail__smtp__ssl=false
# globalSettings__mail__smtp__username=user@example.com
# globalSettings__mail__smtp__password=your_password

# ── 注册控制 ─────────────────────────────────────────────────────────────────
# 注册完账号后取消注释下面这行:
# globalSettings__disableUserRegistration=true

# ── 管理员 ───────────────────────────────────────────────────────────────────
# adminSettings__admins=admin@example.com
EOF

  # 写入 docker-compose.yml
  if [[ "$PROXY_METHOD" == "caddy" ]]; then
    PORTS_BW='    # ports: 不需要直接暴露，由 Caddy 反代'
    NET_BW='    networks:
      - proxy'
    NETWORKS_BW='
networks:
  proxy:
    external: true'
  else
    PORTS_BW='    ports:
      - "127.0.0.1:8080:8080"'
    NET_BW=""
    NETWORKS_BW=""
  fi

  cat > "$BW_DIR/docker-compose.yml" <<EOF
---
services:
  bitwarden:
    image: ghcr.io/bitwarden/lite
    container_name: bitwarden-lite
    restart: always
    env_file:
      - settings.env
${PORTS_BW}
    volumes:
      - ./bwdata:/etc/bitwarden
    mem_limit: 400m
${NET_BW}
${NETWORKS_BW}
EOF

  success "Bitwarden Lite 文件生成完成: $BW_DIR/"
}

# ─── 部署 Caddy 反向代理 ─────────────────────────────────────────────────────
deploy_caddy() {
  step "配置 Caddy 反向代理"

  # 确定上游服务地址
  if [[ "$DEPLOY_METHOD" == "vaultwarden" ]]; then
    UPSTREAM="vaultwarden:80"
  else
    UPSTREAM="bitwarden-lite:8080"
  fi

  # 创建 Docker 外部网络
  if ! docker network ls --format '{{.Name}}' | grep -q '^proxy$'; then
    docker network create proxy
    success "Docker 网络 proxy 已创建"
  else
    info "Docker 网络 proxy 已存在，跳过"
  fi

  mkdir -p "$CADDY_DIR/data" "$CADDY_DIR/config"

  cat > "$CADDY_DIR/docker-compose.yml" <<EOF
---
services:
  caddy:
    image: caddy:latest
    container_name: caddy
    restart: always
    ports:
      - "80:80"
      - "443:443"
      - "443:443/udp"   # HTTP/3
    volumes:
      - ./Caddyfile:/etc/caddy/Caddyfile
      - ./data:/data
      - ./config:/config
    networks:
      - proxy

networks:
  proxy:
    external: true
EOF

  cat > "$CADDY_DIR/Caddyfile" <<EOF
${DOMAIN} {
    reverse_proxy ${UPSTREAM} {
        header_up X-Real-IP {remote_host}
    }

    log {
        level WARN
        output file /data/access.log
    }

    header {
        Strict-Transport-Security "max-age=31536000; includeSubDomains; preload"
        X-Frame-Options "DENY"
        X-Content-Type-Options "nosniff"
        Referrer-Policy "no-referrer"
    }
}
EOF

  # 将 Vaultwarden/Bitwarden 容器加入 proxy 网络（先启动主容器）
  step "启动主服务容器"
  if [[ "$DEPLOY_METHOD" == "vaultwarden" ]]; then
    docker compose -f "$VW_DIR/docker-compose.yml" up -d
  else
    docker compose -f "$BW_DIR/docker-compose.yml" up -d
  fi

  step "启动 Caddy"
  docker compose -f "$CADDY_DIR/docker-compose.yml" up -d

  success "Caddy 启动完成，正在自动申请 HTTPS 证书..."
}

# ─── 部署 Nginx + Certbot ────────────────────────────────────────────────────
deploy_nginx() {
  step "配置 Nginx + Certbot 反向代理"

  if [[ "$DEPLOY_METHOD" == "vaultwarden" ]]; then
    UPSTREAM_PORT="8080"
  else
    UPSTREAM_PORT="8080"
  fi

  apt-get install -y -qq nginx certbot python3-certbot-nginx

  # 申请证书
  info "申请 Let's Encrypt 证书 (确保 ${DOMAIN} DNS 已解析到本机)..."
  certbot --nginx -d "$DOMAIN" --agree-tos -m "admin@${DOMAIN}" --redirect --non-interactive \
    || warn "证书申请失败，请手动运行: certbot --nginx -d ${DOMAIN}"

  cat > "/etc/nginx/sites-available/bitwarden.conf" <<EOF
upstream bitwarden_backend {
    zone bitwarden_backend 64k;
    server 127.0.0.1:${UPSTREAM_PORT};
    keepalive 2;
}

map \$http_upgrade \$connection_upgrade {
    default upgrade;
    ''      close;
}

server {
    listen 80;
    server_name ${DOMAIN};
    return 301 https://\$server_name\$request_uri;
}

server {
    listen 443 ssl http2;
    server_name ${DOMAIN};

    ssl_certificate     /etc/letsencrypt/live/${DOMAIN}/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/${DOMAIN}/privkey.pem;
    ssl_protocols TLSv1.2 TLSv1.3;
    ssl_ciphers HIGH:!aNULL:!MD5;
    ssl_prefer_server_ciphers on;

    add_header Strict-Transport-Security "max-age=31536000; includeSubDomains; preload" always;
    add_header X-Frame-Options "DENY" always;
    add_header X-Content-Type-Options "nosniff" always;
    add_header Referrer-Policy "no-referrer" always;

    client_max_body_size 525M;

    location / {
        proxy_pass http://bitwarden_backend;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
        proxy_connect_timeout 90;
        proxy_send_timeout 90;
        proxy_read_timeout 90;
    }

    # WebSocket — Vaultwarden 实时同步必须
    location /notifications/hub {
        proxy_pass http://bitwarden_backend;
        proxy_http_version 1.1;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection \$connection_upgrade;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
    }

    location /notifications/hub/negotiate {
        proxy_pass http://bitwarden_backend;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
    }
}
EOF

  ln -sf /etc/nginx/sites-available/bitwarden.conf /etc/nginx/sites-enabled/
  nginx -t && systemctl reload nginx

  # 启动主服务容器
  step "启动主服务容器"
  if [[ "$DEPLOY_METHOD" == "vaultwarden" ]]; then
    docker compose -f "$VW_DIR/docker-compose.yml" up -d
  else
    docker compose -f "$BW_DIR/docker-compose.yml" up -d
  fi

  success "Nginx 配置完成"
}

# ─── 配置防火墙 ───────────────────────────────────────────────────────────────
setup_firewall() {
  step "配置 UFW 防火墙"

  if ! command -v ufw &>/dev/null; then
    apt-get install -y -qq ufw
  fi

  ufw --force reset > /dev/null 2>&1
  ufw default deny incoming > /dev/null 2>&1
  ufw default allow outgoing > /dev/null 2>&1
  ufw allow ssh > /dev/null 2>&1
  ufw allow 80/tcp > /dev/null 2>&1
  ufw allow 443/tcp > /dev/null 2>&1
  ufw allow 443/udp > /dev/null 2>&1   # HTTP/3
  ufw --force enable > /dev/null 2>&1

  success "UFW 防火墙已配置 (22/80/443 开放)"
}

# ─── 生成备份脚本 ─────────────────────────────────────────────────────────────
setup_backup() {
  step "生成自动备份脚本"

  if [[ "$DEPLOY_METHOD" == "vaultwarden" ]]; then
    DATA_DIR="$VW_DIR/vw-data"
    CONTAINER="vaultwarden"
  else
    DATA_DIR="$BW_DIR/bwdata"
    CONTAINER="bitwarden-lite"
  fi

  BACKUP_SCRIPT="$HOME/scripts/backup-bitwarden.sh"
  mkdir -p "$HOME/scripts" "$HOME/backups/bitwarden"

  # 生成随机 GPG 加密密语文件
  if [[ ! -f "$HOME/.bitwarden_bk_passphrase" ]]; then
    openssl rand -base64 48 > "$HOME/.bitwarden_bk_passphrase"
    chmod 600 "$HOME/.bitwarden_bk_passphrase"
    success "GPG 加密密语生成: $HOME/.bitwarden_bk_passphrase (请妥善保管!)"
  fi

  cat > "$BACKUP_SCRIPT" <<BACKUP_EOF
#!/bin/bash
set -e

DATE=\$(date +%Y-%m-%d_%H%M)
BACKUP_DIR="\$HOME/backups/bitwarden"
BACKUP_FILE="\$BACKUP_DIR/bitwarden-\$DATE.tar.gz"
DATA_DIR="${DATA_DIR}"
CONTAINER="${CONTAINER}"

mkdir -p "\$BACKUP_DIR"

# 停容器保证 SQLite 一致性
docker stop "\$CONTAINER"

# 打包
tar -czf "\$BACKUP_FILE" -C "\$DATA_DIR" . 2>/dev/null || true

# 重启容器
docker start "\$CONTAINER"

# GPG 加密
gpg --symmetric --cipher-algo AES256 --batch \\
    --passphrase-file "\$HOME/.bitwarden_bk_passphrase" \\
    "\$BACKUP_FILE"
rm -f "\$BACKUP_FILE"

# 保留 30 天
find "\$BACKUP_DIR" -mtime +30 -name "bitwarden-*.gpg" -delete

echo "备份完成: \${BACKUP_FILE}.gpg"
BACKUP_EOF

  chmod +x "$BACKUP_SCRIPT"

  # 注册 cron (每天凌晨 3 点)
  CRON_LINE="0 3 * * * $BACKUP_SCRIPT >> $HOME/scripts/backup.log 2>&1"
  ( crontab -l 2>/dev/null | grep -v "backup-bitwarden" ; echo "$CRON_LINE" ) | crontab -

  success "备份脚本: $BACKUP_SCRIPT"
  success "Cron 任务已注册: 每天凌晨 3:00 自动备份"
  echo ""
  warn "请务必妥善保管加密密语文件: $HOME/.bitwarden_bk_passphrase"
  warn "恢复备份需要此文件！建议另存到安全位置。"
}

# ─── 安装后信息展示 ────────────────────────────────────────────────────────────
post_install_info() {
  echo ""
  echo -e "${BOLD}${GREEN}════════════════════════════════════════════════════════════════${NC}"
  echo -e "${BOLD}${GREEN}  部署完成！${NC}"
  echo -e "${BOLD}${GREEN}════════════════════════════════════════════════════════════════${NC}"
  echo ""

  echo -e "${BOLD}访问地址:${NC}"
  echo "  Web Vault: https://${DOMAIN}"
  if [[ "$DEPLOY_METHOD" == "vaultwarden" ]] && [[ -n "${ADMIN_PASS:-}" ]]; then
    echo "  Admin 后台: https://${DOMAIN}/admin"
  fi
  echo ""

  echo -e "${BOLD}${YELLOW}★ 立即要做的安全操作 (重要！):${NC}"
  echo "  1. 打开 https://${DOMAIN} 注册你的第一个账号"
  if [[ "$DEPLOY_METHOD" == "vaultwarden" ]]; then
    echo "  2. 注册完成后，编辑 $VW_DIR/docker-compose.yml"
    echo "     将 SIGNUPS_ALLOWED 改为 \"false\""
    echo "     然后执行: docker compose -f $VW_DIR/docker-compose.yml up -d"
  else
    echo "  2. 注册完成后，编辑 $BW_DIR/settings.env"
    echo "     取消注释: globalSettings__disableUserRegistration=true"
    echo "     然后执行: docker compose -f $BW_DIR/docker-compose.yml up -d"
  fi
  echo "  3. 在 Vault 账号设置中开启 2FA (Authenticator App)"
  echo "  4. 在账号设置中将 KDF 改为 Argon2id (更安全的密钥派生)"
  echo ""

  echo -e "${BOLD}客户端下载:${NC}"
  echo "  浏览器扩展 / 移动 App / 桌面版: https://bitwarden.com/download/"
  echo "  连接自建服务器: 登录页 → 服务器选项 → 自定义 → 填入 https://${DOMAIN}"
  echo ""

  if [[ "$DEPLOY_METHOD" == "vaultwarden" ]]; then
    echo -e "${BOLD}常用管理命令:${NC}"
    echo "  查看日志: docker compose -f $VW_DIR/docker-compose.yml logs -f"
    echo "  重启:     docker compose -f $VW_DIR/docker-compose.yml restart"
    echo "  升级:     docker compose -f $VW_DIR/docker-compose.yml pull && docker compose -f $VW_DIR/docker-compose.yml up -d"
  else
    echo -e "${BOLD}常用管理命令:${NC}"
    echo "  查看日志: docker compose -f $BW_DIR/docker-compose.yml logs -f"
    echo "  升级:     docker compose -f $BW_DIR/docker-compose.yml pull && docker compose -f $BW_DIR/docker-compose.yml up -d"
  fi

  if [[ "$PROXY_METHOD" == "caddy" ]]; then
    echo "  Caddy 日志: docker compose -f $CADDY_DIR/docker-compose.yml logs -f"
  fi

  echo ""
  echo -e "${BOLD}备份:${NC}"
  echo "  手动备份: bash $HOME/scripts/backup-bitwarden.sh"
  echo "  备份目录: $HOME/backups/bitwarden/"
  echo "  加密密语: $HOME/.bitwarden_bk_passphrase  ← 请保存到安全地方"
  echo ""
}

# ─── MAIN ────────────────────────────────────────────────────────────────────
main() {
  banner
  preflight
  install_docker
  main_menu
  collect_inputs
  generate_admin_token

  if [[ "$DEPLOY_METHOD" == "vaultwarden" ]]; then
    deploy_vaultwarden
  else
    deploy_bitwarden_lite
  fi

  if [[ "$PROXY_METHOD" == "caddy" ]]; then
    deploy_caddy
  else
    deploy_nginx
  fi

  setup_firewall
  setup_backup
  post_install_info
}

main "$@"
