#!/bin/bash
# AlwaysData 定时任务每分钟跑一次，保活 + 每日备份触发。
# 配置走定时任务的 Environment：SITE_URL 必填；
# 备份变量（GITHUB_TOKEN 等）配了才备份。
# 注意：站点 User program 跑在独立容器里，SSH/定时任务上下文看不到
# 它的进程，所以是否活着以访问站点域名为准。站点闲置会被平台停，
# 访问一次域名即可唤醒，平台会重新拉起 python3 app.py。
set -u
cd "$(dirname "$0")"
mkdir -p logs
SITE_URL="${SITE_URL:-}"

site_ok() {
    [ -n "$SITE_URL" ] || return 1
    code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 20 "$SITE_URL/" 2>/dev/null)"
    [ "$code" = "200" ]
}

if ! site_ok; then
    echo "$(date '+%F %T') 站点未响应，已尝试唤醒" >> logs/guardian.log
    sleep 8
    site_ok || echo "$(date '+%F %T') 唤醒后仍未响应，等下一分钟" >> logs/guardian.log
fi

# 每日备份：04:00 后、今天没备过、配了 GitHub 备份变量
if [ -n "${GITHUB_TOKEN:-}" ] && [ -n "${GITHUB_REPO_OWNER:-}" ] \
   && [ -n "${GITHUB_REPO_NAME:-}" ] && [ -n "${ZIP_PASSWORD:-}" ]; then
    today="$(date +%F)"; hour="$(date +%H)"
    if [ "$hour" -ge 4 ] && [ "$(cat logs/.last-backup 2>/dev/null)" != "$today" ]; then
        echo "$today" > logs/.last-backup
        bash backup.sh >> logs/backup.log 2>&1 || true
    fi
fi
exit 0
