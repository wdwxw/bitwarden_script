# Bitwarden / Vaultwarden 一键部署指南

> 版本: 2026-06-16 | 适用: Ubuntu 22.04/24.04 · Debian 12

## 支持方案一览

| 方案 | 镜像 | 内存占用 | 适合场景 |
|------|------|---------|---------|
| **Vaultwarden** (推荐) | `vaultwarden/server` | **~50–100 MB** | 个人/家庭，$5/月 VPS 即可 |
| **Bitwarden Lite** (官方) | `ghcr.io/bitwarden/lite` | **~200–400 MB** | 追求官方品牌，有额外需求 |

| 反向代理 | 证书 | 特点 |
|---------|------|------|
| **Caddy** (推荐) | 自动申请+续期 | 零配置，适合大多数人 |
| **Nginx + Certbot** | 手动申请 | 已有 Nginx 场景 |

---

## 快速开始

### 前置条件

1. **VPS / 服务器**: 最低 1 vCPU + 512 MB RAM，Ubuntu 22.04/24.04 或 Debian 12
2. **域名**: 已解析到服务器 IP（如 `vault.example.com → 1.2.3.4`）
3. **端口**: 服务器开放 80/443

> Bitwarden Lite 用户还需先到 [bitwarden.com/host](https://bitwarden.com/host) 注册获取 **Installation ID** 和 **Installation Key**（免费）

### 运行脚本

```bash
# 上传脚本到服务器（或直接在服务器上下载）
chmod +x deploy-bitwarden.sh
sudo bash deploy-bitwarden.sh
```

脚本会交互式引导完成全部配置，总耗时约 **5–10 分钟**。

---

## 脚本完成后的操作

### 第一步：注册账号

打开浏览器访问 `https://你的域名`，点击「Create account」注册第一个账号。

> 使用真实邮箱，后续 2FA、紧急访问等功能依赖邮件。

### 第二步：关闭公开注册（重要！）

注册完成后立刻关闭，防止陌生人注册。

**Vaultwarden:**
```bash
# 编辑 docker-compose.yml
nano ~/vaultwarden/docker-compose.yml
# 将 SIGNUPS_ALLOWED: "true" 改为 SIGNUPS_ALLOWED: "false"

# 重启生效
docker compose -f ~/vaultwarden/docker-compose.yml up -d
```

**Bitwarden Lite:**
```bash
# 编辑 settings.env
nano ~/bitwarden-lite/settings.env
# 取消注释: globalSettings__disableUserRegistration=true

docker compose -f ~/bitwarden-lite/docker-compose.yml up -d
```

### 第三步：开启 2FA

进入 Vault → **Account Settings** → **Two-step Login**，推荐使用：
- **Authenticator App**（Google Authenticator / Aegis / Bitwarden Authenticator）
- 或 **硬件安全密钥**（YubiKey / FIDO2）

### 第四步：切换 Argon2id KDF（可选但推荐）

Vault → Account Settings → **Encryption Key Settings** → KDF Algorithm 改为 **Argon2id**（Memory: 64MB，Iterations: 3，Parallelism: 4）。

比默认 PBKDF2 更抗 GPU 暴力破解。

---

## 连接客户端

所有平台客户端下载：**https://bitwarden.com/download/**

连接到自建服务器的步骤（以浏览器扩展为例）：

1. 点击扩展图标
2. 登录页面 → 点击邮箱输入框下方「**Self-hosted**」
3. 「Server URL」填入：`https://你的域名`
4. 点击 Save，然后用注册的邮箱/密码登录

iOS/Android App 操作相同：登录页 → 切换服务器 → 填域名。

---

## 日常管理

### Vaultwarden

```bash
# 查看实时日志
docker compose -f ~/vaultwarden/docker-compose.yml logs -f

# 重启
docker compose -f ~/vaultwarden/docker-compose.yml restart

# 升级（建议先备份）
bash ~/scripts/backup-bitwarden.sh
docker compose -f ~/vaultwarden/docker-compose.yml pull
docker compose -f ~/vaultwarden/docker-compose.yml up -d

# 进入管理后台（如果设置了 ADMIN_TOKEN）
# 浏览器访问: https://你的域名/admin
```

### Bitwarden Lite

```bash
docker compose -f ~/bitwarden-lite/docker-compose.yml logs -f
docker compose -f ~/bitwarden-lite/docker-compose.yml pull
docker compose -f ~/bitwarden-lite/docker-compose.yml up -d
```

### Caddy

```bash
# 查看证书申请状态 / 日志
docker compose -f ~/caddy/docker-compose.yml logs -f

# 修改 Caddyfile 后重新加载（无需重启）
docker exec caddy caddy reload --config /etc/caddy/Caddyfile
```

---

## 备份与恢复

脚本已自动配置每天凌晨 3:00 备份，备份文件用 GPG 加密。

### 手动备份

```bash
bash ~/scripts/backup-bitwarden.sh
# 备份文件保存在 ~/backups/bitwarden/
```

### 恢复

```bash
# 1. 解密
gpg --decrypt --passphrase-file ~/.bitwarden_bk_passphrase \
    ~/backups/bitwarden/bitwarden-2026-06-01_0300.tar.gz.gpg \
    > /tmp/restore.tar.gz

# 2. 停服务
docker compose -f ~/vaultwarden/docker-compose.yml down

# 3. 清空数据目录
rm -rf ~/vaultwarden/vw-data/*

# 4. 解包
tar -xzf /tmp/restore.tar.gz -C ~/vaultwarden/vw-data/

# 5. 重启
docker compose -f ~/vaultwarden/docker-compose.yml up -d
```

**关键备份文件（Vaultwarden）:**

| 文件/目录 | 说明 |
|-----------|------|
| `db.sqlite3` | 密码数据库（核心）|
| `rsa_key.pem` / `rsa_key.pub.pem` | RSA 密钥对（**必须备份，丢失无法解密**）|
| `attachments/` | 附件 |
| `config.json` | /admin 后台的设置 |

---

## 安全加固清单

- [x] 注册完账号立刻关闭公开注册（`SIGNUPS_ALLOWED=false`）
- [x] Admin Token 已用 Argon2id hash 保护
- [x] HTTPS 强制（脚本已配置）
- [x] 防火墙 UFW 已配置（脚本已配置）
- [ ] **开启账号 2FA**（注册后手动操作）
- [ ] **KDF 改为 Argon2id**（账号设置中手动操作）
- [ ] 将备份加密密语（`~/.bitwarden_bk_passphrase`）复制到安全位置
- [ ] SSH 登录改为密钥认证，禁用密码登录
- [ ] 考虑通过 Cloudflare 代理，开启 WAF + 限速规则

---

## 常见问题

**Q: 客户端提示「Failed to fetch」**
A: 检查 `DOMAIN` 是否以 `https://` 开头；确认 80/443 端口已开放；Caddy 证书申请需几秒到 1 分钟。

**Q: 移动客户端不实时同步**
A: 需要配置 Push 推送。到 [bitwarden.com/host](https://bitwarden.com/host) 申请 ID/Key，在 docker-compose.yml 中设置：
```yaml
PUSH_ENABLED: "true"
PUSH_INSTALLATION_ID: "你的ID"
PUSH_INSTALLATION_KEY: "你的Key"
```

**Q: `/admin` 后台进不去**
A: 确认 docker-compose.yml 中 `ADMIN_TOKEN` 没有被注释；`.env` 文件里 `$` 必须写为 `$$`。

**Q: 怎么邀请家人使用**
A: 在 Vault 中创建「Organization（组织）」，通过邀请链接或邮件邀请；也可临时开启 `SIGNUPS_ALLOWED=true` → 注册完再关闭。

**Q: 如何升级 Vaultwarden**
A: `docker compose pull && docker compose up -d`，升级前先备份。详见 [GitHub Releases](https://github.com/dani-garcia/vaultwarden/releases)。

---

## 参考资料

- [Vaultwarden Wiki](https://github.com/dani-garcia/vaultwarden/wiki)
- [Bitwarden Lite 官方部署文档](https://bitwarden.com/help/install-and-deploy-lite/)
- [Vaultwarden 环境变量参考](https://github.com/dani-garcia/vaultwarden/blob/main/.env.template)
- [Vaultwarden 安全加固指南](https://github.com/dani-garcia/vaultwarden/wiki/Hardening-Guide)
- [Caddy 文档](https://caddyserver.com/docs/)
