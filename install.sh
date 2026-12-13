#!/bin/bash
# 一键安装：AlwaysData 单进程面板（dashboard + cloudflared + agent 三个
# .so 由一个 Python 进程加载，运行后 .so 自动删除，不留盘）。
#
# 用法（SSH 里执行，交互式逐项询问所有变量）：
#   bash <(curl -fsSL https://raw.githubusercontent.com/yfzoyz/test/main/install.sh)
#
# 所有变量都在脚本里交互完成：ARGO_AUTH / ARGO_DOMAIN / NZ_UUID /
# ZIP_PASSWORD / BACKUP_BRANCH。给了 AlwaysData API token 时，脚本还会
# 自动把变量写进站点 Environment、设好 User program、加每分钟保活
# 定时任务并重启站点；不给 token 则打印变量清单让你手动填后台。
# 变量也可以预先用环境变量传入（非交互），如 ARGO_AUTH=xxx bash install.sh
#
# 安装到 ~/www（可用 INSTALL_DIR 覆盖，仅测试用）。
set -eu

INSTALL_DIR="${INSTALL_DIR:-$HOME/www}"
BRANCH="${BRANCH:-main}"
RAW="https://raw.githubusercontent.com/yfzoyz/test/$BRANCH"
AD_API_BASE="${AD_API_BASE:-https://api.alwaysdata.com/v1}"

mkdir -p "$INSTALL_DIR/data" "$INSTALL_DIR/logs"
cd "$INSTALL_DIR"

for f in app.py backup.sh restore.sh; do
    echo "[install] $f"
    curl -fsSL -o "$f.tmp" "$RAW/$f?t=$(date +%s)"
    mv "$f.tmp" "$f"
done
chmod +x backup.sh restore.sh

# 每日备份的 Deploy Key（推 yfzoyz/test 的 backup 分支）
if [ ! -f backup_key ]; then
    ssh-keygen -t ed25519 -f backup_key -N "" -C "alwaysdata-backup" >/dev/null
    chmod 600 backup_key
    echo "[install] 已生成备份密钥 backup_key"
fi

# 清掉旧版本残留（如果有）
rm -rf .cache
rm -f ./*.so

# ---------- 交互询问所有变量 ----------
# 从 /dev/tty 读，curl | bash 也能交互；无 tty 或 NONINTERACTIVE=1 时跳过。
ask() { # 变量名 提示 是否隐藏 是否必填 默认值
    local var="$1" prompt="$2" secret="${3:-}" required="${4:-}" def="${5:-}"
    local cur="${!var:-}" val=""
    if [ -n "$cur" ]; then return; fi
    if [ "${NONINTERACTIVE:-}" = "1" ]; then
        [ -n "$def" ] && printf -v "$var" '%s' "$def"
        return
    fi
    while :; do
        if [ -n "$def" ]; then
            printf '%s [%s]: ' "$prompt" "$def" > "$ASK_OUT"
        else
            printf '%s: ' "$prompt" > "$ASK_OUT"
        fi
        if [ "$secret" = "secret" ]; then
            IFS= read -rs val < "$ASK_IN"; echo > "$ASK_OUT"
        else
            IFS= read -r val < "$ASK_IN"
        fi
        [ -z "$val" ] && val="$def"
        if [ "$required" = "required" ] && [ -z "$val" ]; then
            echo "  必填，不能为空" > "$ASK_OUT"; continue
        fi
        break
    done
    printf -v "$var" '%s' "$val"
}

# 交互输入源：优先 /dev/tty（curl | bash 也能问），其次 stdin
ASK_IN=/dev/tty; ASK_OUT=/dev/tty
if ! (exec 3</dev/tty) 2>/dev/null; then
    if [ -t 0 ]; then ASK_IN=/dev/stdin; ASK_OUT=/dev/stderr
    else NONINTERACTIVE=1; fi
fi

echo
echo "[install] 逐项填写变量（已用环境变量传入的不会再问）："
ask ARGO_AUTH   "ARGO_AUTH（Cloudflare Tunnel token）" secret required
ask ARGO_DOMAIN "ARGO_DOMAIN（隧道主机名，如 nz.example.com）" "" required
ask NZ_UUID     "NZ_UUID（agent UUID，留空自动生成）"
if [ -z "${NZ_UUID:-}" ]; then
    NZ_UUID="$(cat /proc/sys/kernel/random/uuid 2>/dev/null || python3 -c 'import uuid;print(uuid.uuid4())')"
    echo "[install] 已生成 NZ_UUID: $NZ_UUID"
fi
ask ZIP_PASSWORD "ZIP_PASSWORD（每日备份 zip 密码）" secret required
ask BACKUP_BRANCH "BACKUP_BRANCH（备份分支）" "" "" "backup"
ask AD_ACCOUNT  "AlwaysData 账号名" "" "" "${USER:-$(id -un)}"
ask AD_SITE     "站点域名" "" "" "$AD_ACCOUNT.alwaysdata.net"
ask AD_API_TOKEN "AlwaysData API token（后台 Profile > Tokens，留空则手动填后台）" secret
export ARGO_AUTH ARGO_DOMAIN NZ_UUID ZIP_PASSWORD BACKUP_BRANCH \
       AD_ACCOUNT AD_SITE AD_API_TOKEN AD_API_BASE

# ---------- 用 API 自动写站点设置 ----------
api_ok=0
if [ -n "${AD_API_TOKEN:-}" ]; then
    if python3 - <<'PYEOF'
import base64, json, os, sys, urllib.request, urllib.error

base = os.environ["AD_API_BASE"].rstrip("/")
auth = base64.b64encode(
    f"{os.environ['AD_API_TOKEN']} account={os.environ['AD_ACCOUNT']}:".encode()
).decode()

def call(method, path, body=None):
    req = urllib.request.Request(base + path, method=method,
        data=json.dumps(body).encode() if body is not None else None)
    req.add_header("Authorization", "Basic " + auth)
    if body is not None:
        req.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(req, timeout=60) as r:
            t = r.read().decode(errors="replace")
            return r.status, json.loads(t) if t.strip() else {}
    except urllib.error.HTTPError as e:
        t = e.read().decode(errors="replace")
        try:
            return e.code, json.loads(t)
        except Exception:
            return e.code, {"raw": t[:500]}

site_domain = os.environ["AD_SITE"]
s, sites = call("GET", "/site/")
if s != 200:
    print(f"[install] API 列站点失败 HTTP {s}: {sites}"); sys.exit(1)
if isinstance(sites, dict):
    sites = sites.get("results") or sites.get("data") or []
site = next((x for x in sites
             if site_domain in (x.get("addresses") or [])), None)
if site is None and len(sites) == 1:
    site = sites[0]
if site is None:
    print(f"[install] API 里没找到站点 {site_domain}，"
          f"现有: {[x.get('addresses') for x in sites]}"); sys.exit(1)
sid = site["id"]
print(f"[install] 站点 {site_domain} id={sid}")

env = "\n".join(f"{k}={os.environ[k]}" for k in
                ("ARGO_AUTH", "ARGO_DOMAIN", "NZ_UUID",
                 "ZIP_PASSWORD", "BACKUP_BRANCH"))
s, d = call("PATCH", f"/site/{sid}/", {
    "type": "user_program",
    "command": "python3 app.py",
    "working_directory": "www",
    "environment": env,
})
print(f"[install] 写站点设置+Environment: HTTP {s}")
if s not in (200, 204):
    print(d); sys.exit(1)

# 每分钟保活定时任务（探针与面板同进程，必须外部唤醒）
s, jobs = call("GET", "/job/")
if isinstance(jobs, dict):
    jobs = jobs.get("results") or jobs.get("data") or []
keep_url = f"https://{site_domain}/"
if any(keep_url in str(j.get("argument") or "") for j in jobs):
    print("[install] 保活定时任务已存在，跳过")
else:
    s, d = call("POST", "/job/", {
        "type": "TYPE_URLS",
        "date_type": "FREQUENCY",
        "frequency": 1,
        "frequency_period": "minute",
        "argument": keep_url,
        "annotation": "keepalive",
    })
    print(f"[install] 加保活定时任务: HTTP {s}")
    if s not in (200, 201, 204):
        print(d)

s, d = call("POST", f"/site/{sid}/restart/")
print(f"[install] 重启站点: HTTP {s}")
sys.exit(0 if s in (200, 201, 204) else 1)
PYEOF
    then
        api_ok=1
    else
        echo "[install] API 自动设置失败，改走手动清单"
    fi
fi

echo
if [ "$api_ok" = "1" ]; then
    cat <<EOF
[install] 完成：变量已写入站点 Environment，站点已设为 User program
（Command: python3 app.py，Working directory: www），保活任务已加，
站点已重启。首次启动下载三个 .so 约 130MB，加载后自动删除。

还剩两件手动的：
1. Cloudflare Tunnel 主机名 $ARGO_DOMAIN 的源站填
   https://[<账号IP>]:8443（账号 IP 在后台站点 Command 下方），
   打开 HTTP2 Origin 和 No TLS Verify。localhost 源站不行。
2. 每日备份 Deploy Key 公钥加到
   https://github.com/yfzoyz/test/settings/keys/new
   勾选 Allow write access（公钥见下方）。
然后打开 https://$AD_SITE/ ，默认 admin/admin，第一件事改密码。
EOF
else
    cat <<EOF
[install] 文件已装到 ~/www，请在 AlwaysData 后台手动设置：

1. Web > Sites：Type 选 User program，Command: python3 app.py，
   Working directory: www
2. 同一站点的 Environment 里粘贴：
ARGO_AUTH=$ARGO_AUTH
ARGO_DOMAIN=$ARGO_DOMAIN
NZ_UUID=$NZ_UUID
ZIP_PASSWORD=$ZIP_PASSWORD
BACKUP_BRANCH=$BACKUP_BRANCH
3. Cloudflare Tunnel 主机名 $ARGO_DOMAIN 的源站填
   https://[<账号IP>]:8443，并打开 HTTP2 Origin 和 No TLS Verify。
   localhost 源站不行，不要用。
4. Advanced > Scheduled tasks 加每分钟保活任务，命令：
   curl -s https://$AD_SITE/ >/dev/null
5. 每日备份 Deploy Key 公钥加到
   https://github.com/yfzoyz/test/settings/keys/new
   勾选 Allow write access（公钥见下方）。
6. 回到 Sites 点 Restart，打开 https://$AD_SITE/
   默认 admin/admin，第一件事改密码。
EOF
fi
echo
echo "[install] 备份公钥（加到 yfzoyz/test Deploy keys，勾 Allow write access）："
cat "$INSTALL_DIR/backup_key.pub"
echo
ls -la "$INSTALL_DIR"
