#!/bin/bash
set -euo pipefail

########################################
# AlwaysData 单进程面板一键安装（SSH 一次跑完）
# dashboard + cloudflared + agent 三个 .so 由一个 Python 进程加载，
# 运行后 .so 自动删除，不留盘。安装到 ~/www。
#
# 用法：
#   bash <(curl -fsSL https://raw.githubusercontent.com/yfzoyz/test/main/install.sh)
#   # 交互终端里会先出菜单：1 全新安装 2 备份还原安装
#   # 3 从备份还原（不重装）4 升级 5 卸载；全新安装不还原旧备份
#   # 之后逐项询问所有变量，改站点自动完成（输入后台邮箱密码），
#   # 备份钥匙没加好会停下来等你加完回车重试。
#
# 免交互用法（变量预先给齐就不提问）：
#   ARGO_AUTH=xxx ARGO_DOMAIN=nz.example.com ZIP_PASSWORD=xxx \
#   AD_ADMIN_EMAIL=you@example.com AD_ADMIN_PASSWORD=xxx bash install.sh
#   # 注：AlwaysData 没有 SSH 改站点的命令，自动改站点只能用后台
#   #     邮箱密码走网页表单。
#
# 可选变量：
#   INSTALL_MODE   fresh|restore|restore_only|upgrade|uninstall
#                  交互终端里不设此变量会出菜单选择
#   INSTALL_DIR    默认 ~/www（仅测试用）
#   BRANCH         从哪个分支拉脚本（默认 main）
#   AD_ACCOUNT     默认 $(whoami)
#   AD_SITE        站点域名（默认 <账号>.alwaysdata.net）
#   NZ_UUID        agent UUID（交互时留空自动生成）
#   BACKUP_BRANCH  备份分支（默认 backup；不存在会自动新建）
#   BACKUP         0=不开启每日备份（交互时会先问）
########################################

ACCOUNT_USER=$(whoami)
INSTALL_DIR="${INSTALL_DIR:-$HOME/www}"
BRANCH="${BRANCH:-main}"
RAW="https://raw.githubusercontent.com/yfzoyz/test/$BRANCH"
AD_ACCOUNT="${AD_ACCOUNT:-$ACCOUNT_USER}"
AD_SITE="${AD_SITE:-$AD_ACCOUNT.alwaysdata.net}"
BACKUP_BRANCH_SET="${BACKUP_BRANCH:+1}"
BACKUP_BRANCH="${BACKUP_BRANCH:-backup}"
BACKUP_REPO="${BACKUP_REPO:-}"
BACKUP_REPO_SSH=""
MODE="${INSTALL_MODE:-}"

GREEN='\033[0;32m'; YELLOW='\033[1;33m'; CYAN='\033[0;36m'; RED='\033[0;31m'; NC='\033[0m'
log_info() { echo -e "${CYAN}[INFO]${NC} $*"; }
log_ok()   { echo -e "${GREEN}[OK]${NC} $*"; }
log_warn() { echo -e "${YELLOW}[WARN]${NC} $*"; }
log_err()  { echo -e "${RED}[ERROR]${NC} $*"; }

echo ""
echo "=========================================="
echo "  AlwaysData 单进程面板一键安装"
echo "=========================================="
echo ""

for cmd in curl python3 ssh-keygen git; do
    command -v "$cmd" >/dev/null 2>&1 || { log_err "缺少命令: $cmd"; exit 1; }
done

fetch_file() { # $1=文件名 $2=目标路径
    curl -fsSL -o "$2.tmp" "$RAW/$1?t=$(date +%s)" || { log_err "下载 $1 失败"; exit 1; }
    mv "$2.tmp" "$2"
}

ensure_backup_key() {
    # 生成备份钥匙；交互时停下来等加公钥（回车重试，s 跳过备份）
    # 返回: 0=可达 1=不可达(非交互) 2=用户跳过
    mkdir -p "$INSTALL_DIR"
    if [ ! -f "$INSTALL_DIR/backup_key" ]; then
        ssh-keygen -t ed25519 -N "" -C "alwaysdata-backup" -f "$INSTALL_DIR/backup_key" >/dev/null
        chmod 600 "$INSTALL_DIR/backup_key"
        log_ok "备份钥匙已生成: $INSTALL_DIR/backup_key"
    fi
    if GIT_SSH_COMMAND="ssh -i $INSTALL_DIR/backup_key -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new" \
        git ls-remote "$BACKUP_REPO_SSH" >/dev/null 2>&1; then
        log_ok "备份钥匙已生效，能连上备份仓库了"
        return 0
    fi
    if [ ! -t 0 ]; then
        log_warn "暂时连不上备份仓库（多半是钥匙还没加到仓库）"
        return 1
    fi
    echo ""
    log_warn "还连不上备份仓库，多半是这台机的钥匙还没加到仓库（每个账号都要加一次自己这把，旧的不通用）"
    echo "  请打开 https://github.com/$BACKUP_REPO/settings/keys/new"
    echo "  Title 随便填，把下面整行粘贴进去，勾上 Allow write access（允许写入），点 Add key："
    echo "  ------------------------------------------------------------------"
    cat "$INSTALL_DIR/backup_key.pub"
    echo "  ------------------------------------------------------------------"
    while true; do
        read -r -p "加好后按回车再试一次（输入 s 跳过备份）: " ANS || true
        case "$ANS" in s|S|skip) return 2 ;; esac
        if GIT_SSH_COMMAND="ssh -i $INSTALL_DIR/backup_key -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new" \
            git ls-remote "$BACKUP_REPO_SSH" >/dev/null 2>&1; then
            log_ok "备份钥匙已生效，能连上备份仓库了"
            return 0
        fi
        echo "  还是连不上，检查一下：钥匙是不是加到了 $BACKUP_REPO、Allow write access 勾了没有"
    done
}

ask_backup_branch() {
    [ -t 0 ] || return 0
    [ -n "$BACKUP_BRANCH_SET" ] && return 0
    while true; do
        read -r -p "备份存到哪个分支？直接回车用 backup；想和别的备份分开可以填个新名字（没有会自动新建）: " ANS_BRANCH || true
        ANS_BRANCH="${ANS_BRANCH:-backup}"
        if git check-ref-format --branch "$ANS_BRANCH" >/dev/null 2>&1; then
            BACKUP_BRANCH="$ANS_BRANCH"
            BACKUP_BRANCH_SET=1
            break
        fi
        echo "  分支名不合法（不能有空格和特殊符号），换个名字试试"
    done
    if [ "$BACKUP_BRANCH" != "backup" ]; then log_info "备份分支: $BACKUP_BRANCH"; fi
    return 0
}

ask_backup_repo() {
    # 备份仓库：环境变量 BACKUP_REPO 已给就不问；交互时现场填，无默认
    if [ -z "$BACKUP_REPO" ]; then
        if [ ! -t 0 ]; then
            log_err "开启备份需要 BACKUP_REPO（格式 用户名/仓库名），请用环境变量指定"
            exit 1
        fi
        echo "备份仓库就是一个你自己的 GitHub 仓库，备份文件会存到那里。还没有的话，先去 github.com 新建一个（建议选 Private 私有）。"
        while [ -z "$BACKUP_REPO" ]; do
            read -r -p "请输入备份仓库（格式：GitHub用户名/仓库名，例如 zhangsan/panel-backup）: " BACKUP_REPO || true
            case "$BACKUP_REPO" in
                */*) ;;
                "") echo "  备份仓库不能为空" ;;
                *) echo "  格式不对，要写成 GitHub用户名/仓库名 这样"; BACKUP_REPO="" ;;
            esac
        done
    fi
    BACKUP_REPO_SSH="git@github.com:${BACKUP_REPO}.git"
}

ask_zip_password() {
    # 备份 zip 密码：环境变量已给就不问；交互时输两遍确认
    [ -n "${ZIP_PASSWORD:-}" ] && return 0
    if [ ! -t 0 ]; then
        log_err "开启备份需要 ZIP_PASSWORD，请用环境变量指定"
        exit 1
    fi
    while true; do
        read -r -s -p "给备份文件设个密码（ZIP_PASSWORD，恢复时要用，记好；不回显）: " ZIP_PASSWORD || true
        echo ""
        [ -n "$ZIP_PASSWORD" ] || { echo "  密码不能为空"; continue; }
        read -r -s -p "再输一遍确认: " ZIP_PASSWORD2 || true
        echo ""
        [ "$ZIP_PASSWORD" = "$ZIP_PASSWORD2" ] && break
        echo "  两遍不一样，重新输"
        ZIP_PASSWORD=""
    done
}

configure_site() {
    # 改站点只走自动：邮箱密码走后台网页表单，失败就重新问（Ctrl-C 退出）
    SITE_DONE=0
    ACCOUNT_IP=""
    fetch_file ad_site_config.py "$INSTALL_DIR/ad_site_config.py"
    ACCOUNT_IP=""
    while [ "$SITE_DONE" != "1" ]; do
        if [ -z "${AD_ADMIN_EMAIL:-}" ] || [ -z "${AD_ADMIN_PASSWORD:-}" ]; then
            if [ ! -t 0 ]; then
                log_err "改站点需要 AlwaysData 邮箱密码，请用 AD_ADMIN_EMAIL / AD_ADMIN_PASSWORD 环境变量指定"
                exit 1
            fi
            echo ""
            if [ "$MODE" = "upgrade" ]; then
                echo "升级完成，还需要重启一次站点新版本才生效，脚本代操作。"
            else
                echo "接下来脚本自动修改站点配置（类型、命令、Environment 变量）并 Restart。"
            fi
            read -r -p "AlwaysData 邮箱: " AD_ADMIN_EMAIL || true
            read -r -s -p "AlwaysData 密码（不回显）: " AD_ADMIN_PASSWORD || true
            echo ""
        fi
        log_info "正在帮你改站点配置..."
        SITE_OUT=$(mktemp)
        if AD_ADMIN_EMAIL="$AD_ADMIN_EMAIL" AD_ADMIN_PASSWORD="$AD_ADMIN_PASSWORD" \
            SITE_ENVIRONMENT="$SITE_ENV" \
            python3 "$INSTALL_DIR/ad_site_config.py" \
                --account "$AD_ACCOUNT" --site-address "$AD_SITE" \
                --command "python3 app.py" --working-directory "www" \
                --keepalive-url "https://$AD_SITE/" 2>&1 | tee "$SITE_OUT"; then
            ACCOUNT_IP=$(grep -oE '^ACCOUNT_IP=.*' "$SITE_OUT" | tail -1 | cut -d= -f2- || true)
            log_ok "站点配置已改好"
            SITE_DONE=1
        else
            log_warn "自动改站点没成功，检查邮箱密码后重新输入（Ctrl-C 退出）"
            AD_ADMIN_EMAIL=""; AD_ADMIN_PASSWORD=""
            if [ ! -t 0 ]; then rm -f "$SITE_OUT"; exit 1; fi
        fi
        rm -f "$SITE_OUT"
    done
    unset AD_ADMIN_PASSWORD

}

# ---------- 模式选择（交互菜单） ----------
INSTALLED=0
if [ -f "$INSTALL_DIR/app.py" ] && [ -f "$INSTALL_DIR/data/sqlite.db" ]; then
    INSTALLED=1
fi
if [ -z "$MODE" ] && [ -t 0 ]; then
    if [ "$INSTALLED" = "1" ]; then DEF_CHOICE=4; else DEF_CHOICE=1; fi
    echo "请选择要做什么（输入数字后回车）："
    echo "  1) 全新安装（第一次装，或想重装一个干净的；旧数据会先存到 www_backup_日期时间 文件夹，不会直接删）"
    echo "  2) 备份还原安装（重装，并把之前备份的数据恢复回来）"
    if [ "$INSTALLED" = "1" ]; then
        echo "  3) 从备份还原（程序不动，只把备份里的数据恢复回来）"
        echo "  4) 升级（只更新脚本，你的数据和设置都保留）"
        echo "  5) 卸载（删掉程序和数据，备份仓库里的备份不受影响）"
    else
        echo "  3) 从备份还原（还没装过，不可用）"
        echo "  4) 升级（还没装过，不可用）"
        echo "  5) 卸载（还没装过，不可用）"
    fi
    while [ -z "$MODE" ]; do
        read -r -p "输入序号 [默认 $DEF_CHOICE]: " CHOICE || true
        case "${CHOICE:-$DEF_CHOICE}" in
            1) MODE=fresh ;;
            2) MODE=restore ;;
            3) if [ "$INSTALLED" = "1" ]; then MODE=restore_only; else log_warn "还没装过，不能单独还原，请选 2 备份还原安装"; fi ;;
            4) if [ "$INSTALLED" = "1" ]; then MODE=upgrade; else log_warn "还没装过，不能升级，请选 1 全新安装"; fi ;;
            5) if [ "$INSTALLED" = "1" ]; then MODE=uninstall; else log_warn "还没装过，无需卸载"; fi ;;
            *) log_warn "无效选择: $CHOICE" ;;
        esac
    done
    echo ""
fi
MODE="${MODE:-upgrade}"
case "$MODE" in
    fresh|restore|restore_only|upgrade|uninstall) ;;
    *) log_err "INSTALL_MODE 无效: $MODE（可选 fresh|restore|restore_only|upgrade|uninstall）"; exit 1 ;;
esac
if [ "$INSTALLED" != "1" ] && { [ "$MODE" = "upgrade" ] || [ "$MODE" = "uninstall" ] || [ "$MODE" = "restore_only" ]; }; then
    log_err "还没装过，不能执行 $MODE；请先选 1 全新安装"
    exit 1
fi

# ---------- 卸载 ----------
if [ "$MODE" = "uninstall" ]; then
    echo "将卸载面板：删除 $INSTALL_DIR 下的程序、数据和设置。"
    echo "（备份仓库里的备份文件不受影响；你的 SSH 登录钥匙不会动）"
    if [ -t 0 ]; then
        read -r -p "确认卸载？[y/N]: " ANS || true
        case "$ANS" in y|Y|yes|YES) ;; *) echo "已取消。"; exit 0 ;; esac
    fi
    cd "$INSTALL_DIR"
    rm -rf app.py backup.sh restore.sh ad_site_config.py data logs \
           config.yml cert.pem key.pem .cache ./*.so
    log_ok "已删除面板文件（www 里其余文件保留）"
    if [ -f backup_key ] && [ -t 0 ]; then
        read -r -p "同时删除备份用的钥匙（backup_key）？[y/N]: " ANS || true
        case "$ANS" in y|Y|yes|YES) rm -f backup_key backup_key.pub; log_ok "备份钥匙已删除（记得去备份仓库的 Settings → Deploy keys 里删掉对应的那把钥匙）" ;; esac
    fi
    echo ""
    log_warn "还差最后一步：打开 https://admin.alwaysdata.com/site/ ，把站点类型改回 PHP 并点 Restart（重启），面板才会真正停下来。"
    echo "卸载完成。"
    exit 0
fi

# ---------- 单独还原：不重装，只把备份数据覆盖到现有安装 ----------
if [ "$MODE" = "restore_only" ]; then
    ask_backup_repo
    ask_backup_branch
    ask_zip_password
    rc=0; ensure_backup_key || rc=$?
    if [ "$rc" = "2" ]; then echo "已取消，未改动现有安装。"; exit 0; fi
    if [ "$rc" != "0" ]; then log_err "连不上备份仓库，没法还原，未改动现有安装"; exit 1; fi
    if [ -t 0 ]; then
        read -r -p "将用 $BACKUP_BRANCH 分支的最新备份覆盖现在的面板数据（程序不动），确认？[y/N]: " ANS || true
        case "$ANS" in y|Y|yes|YES) ;; *) echo "已取消，未改动现有安装。"; exit 0 ;; esac
    fi
    fetch_file restore.sh "$INSTALL_DIR/restore.sh"
    chmod +x "$INSTALL_DIR/restore.sh"
    cd "$INSTALL_DIR"
    ZIP_PASSWORD="$ZIP_PASSWORD" BACKUP_BRANCH="$BACKUP_BRANCH" BACKUP_REPO="$BACKUP_REPO" bash restore.sh
    echo ""
    echo "还原完成，接下来自动重启站点让面板用上还原后的数据。"
    SITE_ENV=""
    configure_site
    exit 0
fi

# ---------- 全新/还原安装覆盖已有安装时先确认 ----------
if { [ "$MODE" = "fresh" ] || [ "$MODE" = "restore" ]; } && [ "$INSTALLED" = "1" ] && [ -t 0 ]; then
    echo ""
    if [ "$MODE" = "fresh" ]; then
        log_warn "检测到已经装过：全新安装会把现在的数据先存到 www_backup_日期时间 文件夹，再装一份全新的（旧数据不会带过来）。"
        read -r -p "确认继续全新安装？[y/N]: " ANS || true
    else
        log_warn "检测到已经装过：还原安装会把现在的数据先存到 www_backup_日期时间 文件夹，再用备份里的数据覆盖。"
        read -r -p "确认继续还原安装？[y/N]: " ANS || true
    fi
    case "$ANS" in y|Y|yes|YES) ;; *) echo "已取消，未改动现有安装。"; exit 0 ;; esac
fi

# ---------- 逐项询问变量（升级模式不问，沿用站点 Environment 里的） ----------
BACKUP_ENABLED=1
if [ "$MODE" != "upgrade" ]; then
    if [ -z "${ARGO_AUTH:-}" ]; then
        if [ -t 0 ]; then
            echo "Cloudflare Tunnel 的 token 在 Cloudflare 后台 Zero Trust → Networks → Tunnels 里，"
            echo "点你的隧道 → Configure，token 是一长串字符。"
            while [ -z "${ARGO_AUTH:-}" ]; do
                read -r -s -p "ARGO_AUTH（Cloudflare Tunnel token，不回显）: " ARGO_AUTH || true
                echo ""
                [ -n "$ARGO_AUTH" ] || echo "  不能为空"
            done
        else
            log_err "缺少 ARGO_AUTH，请用环境变量指定"; exit 1
        fi
    fi
    if [ -z "${ARGO_DOMAIN:-}" ]; then
        if [ -t 0 ]; then
            while [ -z "${ARGO_DOMAIN:-}" ]; do
                read -r -p "ARGO_DOMAIN（隧道主机名，探针连面板用的域名，如 nz.example.com）: " ARGO_DOMAIN || true
                case "$ARGO_DOMAIN" in
                    *.*) ;;
                    *) echo "  看着不像域名，要写成 nz.example.com 这样"; ARGO_DOMAIN="" ;;
                esac
            done
        else
            log_err "缺少 ARGO_DOMAIN，请用环境变量指定"; exit 1
        fi
    fi
    if [ -z "${NZ_UUID:-}" ] && [ -t 0 ]; then
        read -r -p "NZ_UUID（探针的 UUID，直接回车自动生成一个）: " NZ_UUID || true
    fi
    if [ -z "${NZ_UUID:-}" ]; then
        NZ_UUID="$(cat /proc/sys/kernel/random/uuid 2>/dev/null || python3 -c 'import uuid;print(uuid.uuid4())')"
        log_info "已生成 NZ_UUID: $NZ_UUID"
    fi

    # 备份：先问是否开启，再配密码/分支/钥匙
    if [ "${BACKUP:-}" = "0" ]; then
        BACKUP_ENABLED=0
    elif [ -t 0 ] && [ "$MODE" != "restore" ] && [ -z "${ZIP_PASSWORD:-}" ]; then
        echo ""
        read -r -p "要不要开启每日自动备份？开启后每天 04:00 自动把面板数据加密备份到 GitHub 仓库。[Y/n]: " ANS || true
        case "$ANS" in n|N|no|NO) BACKUP_ENABLED=0 ;; esac
    fi
    if [ "$BACKUP_ENABLED" = "1" ]; then
        ask_backup_repo
        ask_zip_password
        ask_backup_branch
        rc=0; ensure_backup_key || rc=$?
        case $rc in
            0) BACKUP_READY=1 ;;
            2) BACKUP_ENABLED=0; log_info "已跳过备份" ;;
            *) BACKUP_READY=0 ;;
        esac
    fi
    if [ "$MODE" = "restore" ] && [ "$BACKUP_ENABLED" != "1" ]; then
        if [ -t 0 ]; then
            log_warn "未开启备份，还原跳过，继续全新安装"
            MODE=fresh
        else
            log_err "备份还原安装需要备份，请先开启"; exit 1
        fi
    fi
fi

# ---------- 安装文件 ----------
mkdir -p "$INSTALL_DIR/data" "$INSTALL_DIR/logs"
cd "$INSTALL_DIR"
if { [ "$MODE" = "fresh" ] || [ "$MODE" = "restore" ]; } && [ "$INSTALLED" = "1" ]; then
    BACKUP_DIR="${INSTALL_DIR}_backup_$(date +%Y%m%d_%H%M%S)"
    log_warn "旧数据已存到 $BACKUP_DIR"
    mkdir -p "$BACKUP_DIR"
    for p in data config.yml cert.pem key.pem; do
        [ -e "./$p" ] && mv "./$p" "$BACKUP_DIR/" || true
    done
    mkdir -p data logs
fi
for f in app.py backup.sh restore.sh; do
    log_info "下载 $f"
    fetch_file "$f" "$INSTALL_DIR/$f"
done
chmod +x backup.sh restore.sh
rm -rf .cache
rm -f ./*.so
log_ok "文件已装到 $INSTALL_DIR"

# 还原安装：把最新备份数据覆盖回来
if [ "$MODE" = "restore" ]; then
    log_info "正在用 $BACKUP_BRANCH 分支的最新备份还原..."
    ZIP_PASSWORD="$ZIP_PASSWORD" BACKUP_BRANCH="$BACKUP_BRANCH" BACKUP_REPO="$BACKUP_REPO" bash restore.sh \
        || { log_err "还原失败，请检查 ZIP_PASSWORD 是否和备份时一致"; exit 1; }
fi

# ---------- AlwaysData 站点自动配置 ----------
SITE_DONE=0
SITE_ENV=""
if [ "$MODE" != "upgrade" ]; then
    SITE_ENV="ARGO_AUTH=$ARGO_AUTH
ARGO_DOMAIN=$ARGO_DOMAIN
NZ_UUID=$NZ_UUID"
    if [ "$BACKUP_ENABLED" = "1" ]; then
        SITE_ENV="$SITE_ENV
ZIP_PASSWORD=$ZIP_PASSWORD
BACKUP_BRANCH=$BACKUP_BRANCH
BACKUP_REPO=$BACKUP_REPO"
    fi
fi
export SITE_ENV AD_ACCOUNT AD_SITE

configure_site

# ---------- 健康检查 ----------
PROJECT_URL="https://$AD_SITE"
if [ "$SITE_DONE" = "1" ]; then
    log_info "等面板能打开（首次启动要下载约 130MB 的 .so，可能要等一两分钟）..."
    HEALTH_OK=0
    for _ in $(seq 1 30); do
        CODE=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "$PROJECT_URL/" || echo 000)
        if [ "$CODE" = "200" ]; then log_ok "面板可访问: $PROJECT_URL (HTTP 200)"; HEALTH_OK=1; break; fi
        sleep 4
    done
    if [ "$HEALTH_OK" != "1" ]; then
        log_warn "面板暂时还打不开：可能还在下载，或隧道源站还没改对（见下方说明）"
    fi
fi

# ---------- 汇总 ----------
echo ""
echo "=========================================="
echo "  安装完成"
echo "=========================================="
echo "  面板地址: $PROJECT_URL"
echo "  用户名:   admin"
if [ "$MODE" = "restore" ]; then
    echo "  密码:     用备份里原来的面板密码登录"
else
    echo "  密码:     admin（第一次登录后请改掉）"
fi
if [ "$MODE" != "upgrade" ]; then
    echo "  隧道域名: ${ARGO_DOMAIN:-}"
    if [ "$BACKUP_ENABLED" = "1" ]; then
        echo "  每日备份: 已开启（每天 04:00 后自动备份到 $BACKUP_REPO 的 $BACKUP_BRANCH 分支）"
    else
        echo "  每日备份: 没开启。以后想开，重新运行安装命令选开启即可"
    fi
fi
echo ""
echo "  还剩一件脚本替不了的：Cloudflare Tunnel 主机名 ${ARGO_DOMAIN:-<隧道域名>} 的源站"
if [ -n "${ACCOUNT_IP:-}" ]; then
    echo "  填 https://[$ACCOUNT_IP]:8443，并打开 HTTP2 Origin 和 No TLS Verify。"
else
    echo "  填 https://[<账号IP>]:8443（账号 IP 在后台站点 Command 下方有提示），"
    echo "  并打开 HTTP2 Origin 和 No TLS Verify。"
fi
echo "  localhost 源站不行，不要用。"
if [ -f "$INSTALL_DIR/backup_key.pub" ] && [ "$MODE" != "upgrade" ] && [ "$BACKUP_ENABLED" = "1" ] && [ "${BACKUP_READY:-0}" != "1" ]; then
    echo ""
    echo "  备份钥匙还没生效，把下面整行加到 https://github.com/$BACKUP_REPO/settings/keys/new"
    echo "  勾上 Allow write access："
    echo "  ------------------------------------------------------------------"
    cat "$INSTALL_DIR/backup_key.pub"
    echo "  ------------------------------------------------------------------"
fi
echo "=========================================="
