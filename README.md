# test

## Nezha dashboard .so

把哪吒面板（[nezhahq/nezha](https://github.com/nezhahq/nezha)，Apache-2.0）
指定版本（默认 `v2.2.10`）构建成 c-shared 动态库
`dashboard-amd64.so` / `dashboard-arm64.so`，由宿主进程（如 Python）用
`ctypes.CDLL` 加载运行，面板不再是独立进程。

构建：Actions 手动触发 `Build dashboard .so`，产物发到 Release
`dashboard-so-<version>`。构建在 ubuntu-22.04（glibc 2.35），
Debian 12（glibc 2.36）可直接加载；amd64 产物在 CI 里做过
ctypes 加载 + HTTP 200 冒烟测试。

接口（与 bot/agent 的 .so 同风格，JSON 字符串参数）：

```python
import ctypes, json

lib = ctypes.CDLL("./dashboard-amd64.so")
start = lib.StartNezhaDashboard
start.argtypes = [ctypes.c_char_p]
start.restype = ctypes.c_int

code = start(json.dumps({
    "workdir": ".",                 # 工作目录，config/db 相对它
    "config": "data/config.yaml",   # 可选，默认值即此
    "db": "data/sqlite.db",         # 可选，默认值即此
    "memlimit_mb": 128,             # 可选，Go 内存软上限
    "gomaxprocs": 2,                # 可选
}).encode())
# code: 0=已启动（后台 goroutine），1=参数错误，2=已启动过
# 面板退出时宿主进程一并退出，交给守护进程整进程拉起；
# StopNezhaDashboard() 同样是退出宿主进程。
```

监听端口、HTTPS、密钥等仍由 `data/config.yaml` 决定，与二进制版一致。

## AlwaysData 一键安装（单进程版）

dashboard + cloudflared（bot .so）+ agent（v1 .so）三个 .so 由一个
Python 进程加载运行，进程列表只看到 `python3 app.py`。安装到 `~/www`，
配置全部走站点 Environment 变量，没有 env 文件；每次启动时下载三个
.so，加载后立即删除，磁盘上不留 .so，重启自动重新下载。

SSH 里一键安装：

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/yfzoyz/test/main/install.sh)
```

然后按脚本输出在 AlwaysData 后台设置：站点 Type 选 User program、
Command `python3 app.py`、Working directory `www`；Environment 添加
`ARGO_AUTH`（隧道 token）、`ARGO_DOMAIN`（隧道主机名）、`NZ_UUID`；
Cloudflare Tunnel 源站填 `https://[<账号IP>]:8443` 并打开
HTTP2 Origin + No TLS Verify（localhost 源站不行）；
再加每分钟保活定时任务，命令 `curl -s https://<账号>.alwaysdata.net/ >/dev/null`
（探针与面板同进程，进程被闲置停掉时探针拉不起自己，必须外部唤醒；
也可用 Cronhub 监控 ping 站点域名代替）。Restart 后打开站点域名，
默认 `admin/admin`，第一件事改密码。

文件：`install.sh` 一键安装；`app.py` 单进程启动器；
`backup.sh` / `restore.sh` 数据备份恢复。每日备份是内置的：
install.sh 生成 `backup_key` 密钥对，把公钥加到
[本仓库 Deploy keys](https://github.com/yfzoyz/test/settings/keys)
并勾选 Allow write access，Environment 里填 `ZIP_PASSWORD`，
app.py 每天 04:00（北京时间）后自动加密打包推到本仓库
`backup` 分支（保留最新 5 份，Environment 里设 `BACKUP_BRANCH`
可改分支名），不用另加定时任务，也不需要任何 GitHub Token / 仓库名变量。
安装脚本本身也支持分支：`BRANCH=<分支> bash <(curl .../install.sh)`。

安装交互参考 AlwaysData-baihu：先出菜单（1 全新安装 /
2 备份还原安装 / 3 从备份还原 / 4 升级 / 5 卸载，未装时
3/4/5 不可用），再逐项询问 `ARGO_AUTH` / `ARGO_DOMAIN` /
`NZ_UUID`（留空自动生成），问是否开启每日备份（开启才问
`ZIP_PASSWORD` 两遍确认和 `BACKUP_BRANCH`，备份钥匙没加好
会停下来等你加完按回车重试，输入 s 跳过）。改站点那步可选
自动修改（AlwaysData 邮箱密码走网页表单，或预先给
`AD_API_KEY` 走 API，都会写 Environment、加保活任务、重启）
或手动操作（打印清单自己填后台）。变量也可预先用环境变量
传入走非交互。
运行后 www 里只保留这些脚本、`data/`、`config.yml`、`cert.pem`/`key.pem`。
