#!/bin/bash
# 每日备份：data/ + config.yml 加密打包，用 Deploy Key 推到
# 备份仓库的 backup 分支（保留最新 5 份）。
# 前置：install.sh 生成的 backup_key.pub 已添加到
# 备份仓库 Settings → Deploy keys 并勾选 Allow write access。
# 环境变量只需要 ZIP_PASSWORD（站点 Environment）。
set -eu
cd "$(dirname "$0")"
WORK_DIR="$(pwd)"
[ -n "${BACKUP_REPO:-}" ] || { echo "缺少 BACKUP_REPO（格式 用户名/仓库名）"; exit 1; }
REPO_SSH="git@github.com:${BACKUP_REPO}.git"
BRANCH="${BACKUP_BRANCH:-backup}"
KEEP="${BACKUP_KEEP_COUNT:-5}"
TRANSFERS_KEEP_DAYS="${TRANSFERS_KEEP_DAYS:-7}"

ts() { TZ='Asia/Shanghai' date '+%Y-%m-%d %H:%M:%S'; }
log() { echo "[$(ts)] $*"; }

[ -n "${ZIP_PASSWORD:-}" ] || { log "缺少 ZIP_PASSWORD，跳过备份"; exit 1; }
[ -f backup_key ] || { log "缺少 backup_key（install.sh 生成），跳过备份"; exit 1; }
[ -d data ] || { log "data 目录不存在，跳过备份"; exit 1; }
for cmd in git sqlite3 zip ssh; do
    command -v "$cmd" >/dev/null || { log "缺少命令: $cmd"; exit 1; }
done
chmod 600 backup_key
export GIT_SSH_COMMAND="ssh -i $WORK_DIR/backup_key -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new"
export GIT_AUTHOR_NAME="backup" GIT_AUTHOR_EMAIL="backup@localhost"
export GIT_COMMITTER_NAME="backup" GIT_COMMITTER_EMAIL="backup@localhost"

TEMP_DIR="$(mktemp -d /tmp/panel-backup-XXXXXX)"
trap 'rm -rf "$TEMP_DIR"' EXIT
mkdir -p "$TEMP_DIR/data"

# 在线备份数据库
if [ -f data/sqlite.db ]; then
    sqlite3 data/sqlite.db "PRAGMA wal_checkpoint(PASSIVE);" >/dev/null 2>&1 || true
    sqlite3 data/sqlite.db ".timeout 60000" ".backup '$TEMP_DIR/data/sqlite.db'"
    sqlite3 "$TEMP_DIR/data/sqlite.db" ".timeout 60000" \
        "DELETE FROM transfers WHERE created_at < date('now','-${TRANSFERS_KEEP_DAYS} days');" \
        >/dev/null 2>&1 || true
    sqlite3 "$TEMP_DIR/data/sqlite.db" ".timeout 60000" "VACUUM;" >/dev/null 2>&1 || true
fi
for item in data/*; do
    [ -e "$item" ] || continue
    case "$(basename "$item")" in
        sqlite.db|sqlite.db-wal|sqlite.db-shm|upload) ;;
        *) cp -R "$item" "$TEMP_DIR/data/" 2>/dev/null || true ;;
    esac
done
rm -f "$TEMP_DIR/data/"*.log 2>/dev/null || true
[ -f config.yml ] && cp config.yml "$TEMP_DIR/config.yml"

BACKUP_FILE="data-$(TZ='Asia/Shanghai' date '+%Y-%m-%d-%H-%M-%S').zip"
cd "$TEMP_DIR"
targets="data/"
[ -f config.yml ] && targets="$targets config.yml"
zip -r -1 -P "$ZIP_PASSWORD" "$BACKUP_FILE" $targets >/dev/null
log "打包完成: $BACKUP_FILE ($(du -h "$BACKUP_FILE" | cut -f1))"

# 推到 backup 分支（不存在则建孤儿分支）
if git clone -q --depth 1 --branch "$BRANCH" "$REPO_SSH" repo 2>/dev/null; then
    cd repo
else
    git init -q -b "$BRANCH" repo
    cd repo
    git remote add origin "$REPO_SSH"
fi
cp "$TEMP_DIR/$BACKUP_FILE" .
# 只保留最新 KEEP 份
ls data-*.zip 2>/dev/null | sort -r | tail -n +$((KEEP + 1)) | while read -r old; do
    rm -f "$old"
    log "删除旧备份: $old"
done
cat > README.md <<EOF
# 数据备份

最新备份: $BACKUP_FILE（$(ts) Asia/Shanghai）
恢复: 在 www 目录执行 ZIP_PASSWORD=<密码> bash restore.sh
EOF
git add -A
git commit -q -m "backup: $BACKUP_FILE"
git push -q origin "$BRANCH"
log "备份完成并推送到 $BACKUP_REPO 的 $BRANCH 分支: $BACKUP_FILE"
