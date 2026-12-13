#!/bin/bash
# 恢复最新备份：用 Deploy Key 从备份仓库的 backup 分支拉取。
# 用法：ZIP_PASSWORD=<密码> bash restore.sh [指定文件名]
set -eu
cd "$(dirname "$0")"
WORK_DIR="$(pwd)"
[ -n "${BACKUP_REPO:-}" ] || { echo "缺少 BACKUP_REPO（格式 用户名/仓库名）"; exit 1; }
REPO_SSH="git@github.com:${BACKUP_REPO}.git"
BRANCH="${BACKUP_BRANCH:-backup}"

ts() { TZ='Asia/Shanghai' date '+%Y-%m-%d %H:%M:%S'; }
log() { echo "[$(ts)] $*"; }

[ -n "${ZIP_PASSWORD:-}" ] || { log "缺少 ZIP_PASSWORD"; exit 1; }
[ -f backup_key ] || { log "缺少 backup_key（install.sh 生成）"; exit 1; }
chmod 600 backup_key
export GIT_SSH_COMMAND="ssh -i $WORK_DIR/backup_key -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new"

TEMP_DIR="$(mktemp -d /tmp/panel-restore-XXXXXX)"
trap 'rm -rf "$TEMP_DIR"' EXIT

git clone -q --depth 1 --branch "$BRANCH" "$REPO_SSH" "$TEMP_DIR/repo"
cd "$TEMP_DIR/repo"
BACKUP_FILE="${1:-$(ls data-*.zip 2>/dev/null | sort -r | head -n1)}"
[ -n "$BACKUP_FILE" ] && [ -f "$BACKUP_FILE" ] || { log "未找到备份文件"; exit 1; }
log "恢复备份: $BACKUP_FILE"
unzip -t -P "$ZIP_PASSWORD" "$BACKUP_FILE" >/dev/null || { log "zip 验证失败（密码错误？）"; exit 1; }
mkdir -p "$TEMP_DIR/extract"
unzip -P "$ZIP_PASSWORD" -o "$BACKUP_FILE" -d "$TEMP_DIR/extract" >/dev/null

if [ -f "$TEMP_DIR/extract/data/sqlite.db" ]; then
    EXTRACT_DATA="$TEMP_DIR/extract/data"
elif [ -f "$TEMP_DIR/extract/sqlite.db" ]; then
    EXTRACT_DATA="$TEMP_DIR/extract"
else
    log "备份中未找到 sqlite.db"; exit 1
fi
mkdir -p "$WORK_DIR/data"
cp -R "$EXTRACT_DATA"/* "$WORK_DIR/data/"
[ -f "$TEMP_DIR/extract/config.yml" ] && cp "$TEMP_DIR/extract/config.yml" "$WORK_DIR/config.yml"
log "恢复完成，重启站点生效"
