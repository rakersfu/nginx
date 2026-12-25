# Nginx（Ubuntu 静态 OpenSSL 构建）

本仓库提供 Nginx 二进制构建工作流，以及通过 systemd 安装和运行 Nginx 的脚本。

## 构建信息

GitHub Actions 工作流 [nginx-ubuntu-static-openssl.yml](.github/workflows/nginx-ubuntu-static-openssl.yml) 使用 Ubuntu 22.04 构建：

| 组件 | 版本 / 方式 |
| --- | --- |
| Nginx | 1.30.7 |
| OpenSSL | 4.1.0，编译为静态库并静态链接进 Nginx |
| PCRE | 使用系统 PCRE，运行时仍需相应的 PCRE 动态库 |
| glibc | 使用 Ubuntu 系统 glibc，**不是完全静态的独立二进制文件** |

启用的 Nginx 模块包括 HTTP SSL、HTTP/2 和 gzip static。工作流通过 `--with-openssl-opt=no-shared` 构建 OpenSSL，并将产物发布为 GitHub Release 中的单个 `nginx` 二进制文件。

### 触发构建

在 GitHub 仓库的 **Actions** 页面选择 `nginx-ubuntu-static-openssl` 工作流并点击 **Run workflow**。工作流完成后，可在 [Releases](https://github.com/rakersfu/nginx/releases) 下载对应版本的 `nginx` 文件。当前构建版本为 [nginx-ubuntu-1.30.7](https://github.com/rakersfu/nginx/releases/tag/nginx-ubuntu-1.30.7)。

## 安装

推荐使用仓库提供的安装脚本。脚本需要在使用 systemd 的 Linux 系统上以 root 权限运行，并使用 `curl` 和 `file` 下载、检查二进制文件。Ubuntu/Debian 环境可先安装运行依赖：

```bash
sudo apt update
sudo apt install -y curl file libpcre3
```

下载并运行脚本：

```bash
curl -fsSL \
  https://raw.githubusercontent.com/rakersfu/nginx/main/install_nginx_from_gitee_standalone.sh \
  -o install_nginx_from_gitee_standalone.sh.sh
sudo bash install_nginx_from_gitee_standalone.sh.sh
```

该脚本从 Gitee 下载 Nginx 二进制文件和 `mime.types`，安装后会测试配置、创建并启用 `nginx.service`，然后启动服务。**注意：脚本下载地址独立于上面的 GitHub Actions Release**；脚本当前使用的二进制发布地址为 Gitee 上的 `v1.30.7/nginx`。

> **重要：** 脚本会停止并禁用已有的 `nginx` 服务，替换 systemd 服务文件，删除 `/usr/local/sbin/nginx` 和 `/usr/local/bin/nginx` 中已有的 Nginx 文件；它会重新生成 `/opt/nginx/conf/nginx.conf`，并在 `/opt/navpage` 写入默认页面。运行前请备份现有配置和站点文件。

### 安装路径

| 内容 | 路径 |
| --- | --- |
| Nginx 可执行文件 | `/usr/local/sbin/nginx` |
| 主配置文件 | `/opt/nginx/conf/nginx.conf` |
| MIME 类型 | `/opt/nginx/conf/mime.types` |
| 日志及 PID 文件 | `/opt/nginx/logs/` |
| SSL 证书目录 | `/opt/nginx/ssl/` |
| 默认静态站点 | `/opt/navpage/` |
| systemd 服务 | `/etc/systemd/system/nginx.service` |

## 验证和日常管理

```bash
# 检查版本、编译选项和动态依赖
sudo /usr/local/sbin/nginx -v
sudo /usr/local/sbin/nginx -V
ldd /usr/local/sbin/nginx

# 检查配置并查看服务状态
sudo /usr/local/sbin/nginx -t -c /opt/nginx/conf/nginx.conf
sudo systemctl status nginx
curl -I http://localhost/
```

服务管理：

```bash
sudo systemctl start nginx
sudo systemctl stop nginx
sudo systemctl restart nginx
sudo systemctl reload nginx
sudo systemctl enable nginx
sudo systemctl disable nginx
```

修改 `/opt/nginx/conf/nginx.conf` 后，先运行 `nginx -t -c /opt/nginx/conf/nginx.conf` 检查配置，再执行 `sudo systemctl reload nginx`。日志位于 `/opt/nginx/logs/access.log` 和 `/opt/nginx/logs/error.log`；服务启动失败时可查看：

```bash
sudo journalctl -u nginx -n 50 --no-pager
```

## 运行环境说明

二进制是在 Ubuntu 22.04 上构建的，并依赖目标系统提供的 glibc 和 PCRE 动态库。其他发行版或较旧系统不保证兼容；如启动时报缺少共享库，可用 `ldd /usr/local/sbin/nginx` 检查，并安装对应发行版的 PCRE 运行库。监听 80 端口还需要相应权限，且需确认该端口未被其他服务占用。
