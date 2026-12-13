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
