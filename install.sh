#!/bin/bash
# 一键安装：AlwaysData 单进程面板（dashboard + cloudflared + agent 三个
# .so 由一个 Python 进程加载，运行后 .so 自动删除，不留盘）。
#
# 用法（SSH 里执行）：
#   bash <(curl -fsSL https://raw.githubusercontent.com/yfzoyz/test/main/install.sh)
#
# 安装到 ~/www（可用 INSTALL_DIR 覆盖，仅测试用）。
# 配置全部走站点 Environment 变量，不写 env 文件。
set -eu

INSTALL_DIR="${INSTALL_DIR:-$HOME/www}"
RAW="https://raw.githubusercontent.com/yfzoyz/test/main"

mkdir -p "$INSTALL_DIR/data" "$INSTALL_DIR/logs"
cd "$INSTALL_DIR"

for f in app.py backup.sh restore.sh; do
    echo "[install] $f"
    curl -fsSL -o "$f.tmp" "$RAW/$f?t=$(date +%s)"
    mv "$f.tmp" "$f"
done
chmod +x backup.sh restore.sh

# 清掉旧版本残留（如果有）
rm -rf .cache
rm -f ./*.so

cat <<'EOF'

[install] 文件已装到 ~/www，接下来在 AlwaysData 后台设置：

1. Web > Sites，站点设置：
   - Type: User program
   - Command: python3 app.py
   - Working directory: www
2. 同一站点的 Environment 里添加变量：
   - ARGO_AUTH    Cloudflare Tunnel 的 token
   - ARGO_DOMAIN  隧道主机名（agent 连接用，如 nz.example.com）
   - NZ_UUID      agent 的 UUID
   （可选备份变量：GITHUB_TOKEN / GITHUB_REPO_OWNER / GITHUB_REPO_NAME / ZIP_PASSWORD）
3. Cloudflare Tunnel 主机名源站填 https://[<账号IP>]:8443
   （账号 IP 在站点 Command 下方有提示），并打开
   HTTP2 Origin 和 No TLS Verify。localhost 源站不行，不要用。
4. Advanced > Scheduled tasks 加每分钟保活任务，命令直接填：
   curl -s https://<账号>.alwaysdata.net/ >/dev/null
   （探针和面板是同一个进程，进程被平台闲置停掉时探针也一起死，
   拉不起来自己，必须靠外部访问站点域名唤醒。也可以用 Cronhub
   监控定时 ping 这个域名，二选一即可。）
   要每日备份再加一个每天的任务：bash /home/<账号>/www/backup.sh
   并在该任务 Environment 里加备份变量。
5. 回到 Sites 点 Restart。首次启动会下载三个 .so（约 130MB），
   加载后自动删除，www 里只留 app.py 和数据文件。
6. 打开站点域名，默认 admin/admin，第一件事改密码。
EOF
ls -la "$INSTALL_DIR"
