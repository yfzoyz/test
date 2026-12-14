#!/usr/bin/env python3
"""Single-process launcher for AlwaysData: dashboard + cloudflared + agent,
all as .so libraries loaded into this Python process (ctypes), so the
process list only shows python3.

Installed directly in ~/www (site Working directory = www,
Command = python3 app.py). All configuration comes from the site
Environment variables, no env file:

  ARGO_AUTH    Cloudflare Tunnel token
  ARGO_DOMAIN  tunnel hostname the agent connects to (e.g. nz.example.com)
  NZ_UUID      agent UUID
  PORT         injected by AlwaysData

Daily backup is built in: set ZIP_PASSWORD and BACKUP_REPO
(owner/repo, no default) in Environment, add backup_key.pub as a
write Deploy Key on that repo, and app.py runs backup.sh once a day
after 04:00 (Asia/Shanghai), pushing to its backup branch. Optional: DASHBOARD_VERSION, SO_BASE_URL.

The three .so files are downloaded from the yfzoyz/test GitHub Release
on every start, loaded, and deleted right after loading, so no .so
stays on disk. A restart simply downloads them again.
"""
import ctypes
import datetime
import json
import os
import re
import signal
import subprocess
import tempfile
import sys
import threading
import time
import urllib.request

ROOT = os.path.dirname(os.path.abspath(__file__))
os.chdir(ROOT)
# .so files are staged in /tmp (tmpfs), not in www: www is NFS, where
# unlinking a mapped library leaves a hidden .nfsXXXX file behind until
# the process exits. In tmpfs the name is gone right after loading.
CACHE = None

PORT = int(os.environ.get("PORT") or 8100)
ARGO_AUTH = os.environ.get("ARGO_AUTH", "")
ARGO_DOMAIN = os.environ.get("ARGO_DOMAIN", "")
NZ_UUID = os.environ.get("NZ_UUID", "")
ARCH = "arm64" if os.uname().machine in ("arm64", "aarch64") else "amd64"
VERSION = os.environ.get("DASHBOARD_VERSION", "v2.2.10")
SO_BASE = os.environ.get(
    "SO_BASE_URL",
    f"https://github.com/yfzoyz/test/releases/download/dashboard-so-{VERSION}",
).rstrip("/")

# Go runtime knobs are read by every .so runtime at load time.
os.environ.setdefault("GOGC", "50")
os.environ.setdefault("GOMEMLIMIT", "64MiB")


def log(msg):
    print(f"[app] {msg}", flush=True)


def ensure_config():
    """listen_port follows PORT, and the HTTPS 8443 block must replace
    the `https: {}` the dashboard writes on first boot, otherwise gRPC
    through the tunnel has nothing to dial."""
    os.makedirs("data", exist_ok=True)
    os.makedirs("logs", exist_ok=True)
    cfg_path = os.path.join("data", "config.yaml")
    if not os.path.exists(cfg_path):
        # Fresh install: still fall through so tls/install_host/https
        # get written on the very first boot, not only after a restart.
        text = f"listen_port: {PORT}\nlanguage: zh_CN\n"
    else:
        text = open(cfg_path, encoding="utf-8").read()
    if re.search(r"^listen_port:", text, re.M):
        text = re.sub(r"^listen_port:.*$", f"listen_port: {PORT}", text, flags=re.M)
    else:
        text += f"listen_port: {PORT}\n"
    if ARGO_DOMAIN:
        if not (os.path.exists("cert.pem") and os.path.exists("key.pem")):
            subprocess.run(
                ["openssl", "req", "-x509", "-newkey", "ec",
                 "-pkeyopt", "ec_paramgen_curve:P-256", "-nodes",
                 "-keyout", "key.pem", "-out", "cert.pem",
                 "-days", "3650", "-subj", f"/CN={ARGO_DOMAIN}"],
                check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            os.chmod("key.pem", 0o600)
        if re.search(r"^tls:", text, re.M):
            text = re.sub(r"^tls:.*$", "tls: true", text, flags=re.M)
        else:
            text += "tls: true\n"
        if re.search(r"^install_host:", text, re.M):
            text = re.sub(r"^install_host:.*$",
                          f"install_host: {ARGO_DOMAIN}:443", text, flags=re.M)
        else:
            text += f"install_host: {ARGO_DOMAIN}:443\n"
        text = re.sub(r"^https:[ \t]*\{\}[ \t]*\n", "", text, flags=re.M)
        # Point the HTTPS listener at cert.pem/key.pem (also migrates
        # configs written by older versions with different file names).
        text = re.sub(r"^(\s*tls_cert_path:).*$", rf"\1 {ROOT}/cert.pem",
                      text, flags=re.M)
        text = re.sub(r"^(\s*tls_key_path:).*$", rf"\1 {ROOT}/key.pem",
                      text, flags=re.M)
        if not re.search(r"^https:", text, re.M):
            text += ("https:\n"
                     "  listen_port: 8443\n"
                     f"  tls_cert_path: {ROOT}/cert.pem\n"
                     f"  tls_key_path: {ROOT}/key.pem\n")
    with open(cfg_path, "w", encoding="utf-8") as f:
        f.write(text)


def load_lib(name):
    """Download name from the Release, load it, delete the file.
    The loaded library stays mapped in memory after unlinking."""
    global CACHE
    if CACHE is None:
        CACHE = tempfile.mkdtemp(prefix="app-so-")
    path = os.path.join(CACHE, name)
    url = f"{SO_BASE}/{name}"
    for attempt in range(1, 4):
        try:
            log(f"downloading {name} (attempt {attempt})")
            req = urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0"})
            with urllib.request.urlopen(req, timeout=120) as r, \
                    open(path + ".tmp", "wb") as f:
                while True:
                    chunk = r.read(1 << 20)
                    if not chunk:
                        break
                    f.write(chunk)
            os.rename(path + ".tmp", path)
            break
        except Exception as e:
            log(f"download {name} failed: {e}")
            if attempt == 3:
                sys.exit(1)
            time.sleep(5)
    lib = ctypes.CDLL(path)
    try:
        os.unlink(path)
    except OSError:
        pass
    log(f"{name} loaded and deleted")
    return lib


def start_dashboard():
    lib = load_lib(f"dashboard-{ARCH}.so")
    fn = lib.StartNezhaDashboard
    fn.argtypes = [ctypes.c_char_p]
    fn.restype = ctypes.c_int
    payload = json.dumps({"workdir": ROOT, "memlimit_mb": 96, "gomaxprocs": 2})
    code = fn(payload.encode())
    log(f"dashboard started (code {code}), port {PORT}")
    if code != 0:
        sys.exit(1)
    return lib


def start_cloudflared():
    if not ARGO_AUTH:
        log("no ARGO_AUTH in Environment, skip tunnel")
        return None
    lib = load_lib(f"bot-{ARCH}.so")
    fn = lib.StartCloudflared
    fn.argtypes = [ctypes.c_char_p]
    fn.restype = ctypes.c_int
    payload = json.dumps({"args": [
        "tunnel", "--edge-ip-version", "auto", "--no-autoupdate",
        "--protocol", "http2", "--ha-connections", "2",
        "run", "--token", ARGO_AUTH,
    ]})
    code = fn(payload.encode())
    log(f"cloudflared started (code {code})")
    return lib


def agent_config():
    """Wait for the dashboard to generate agent_secret_key, then write
    config.yml once."""
    if os.path.exists("config.yml"):
        return True
    if not NZ_UUID:
        log("no NZ_UUID in Environment, skip agent")
        return False
    secret = ""
    for _ in range(30):
        try:
            text = open("data/config.yaml", encoding="utf-8").read()
            m = re.search(r"^agent_secret_key:[ \t]*(\S+)", text, re.M)
            if m:
                secret = m.group(1)
                break
        except OSError:
            pass
        time.sleep(2)
    if not secret:
        log("agent_secret_key not found, skip agent")
        return False
    with open("config.yml", "w", encoding="utf-8") as f:
        f.write(f"""client_secret: {secret}
debug: false
disable_auto_update: true
disable_command_execute: false
disable_force_update: true
disable_nat: false
disable_send_query: false
gpu: false
insecure_tls: false
ip_report_period: 1800
report_delay: 3
server: {ARGO_DOMAIN}:443
skip_connection_count: true
skip_procs_count: true
temperature: false
tls: true
use_gitee_to_upgrade: false
use_ipv6_country_code: false
uuid: {NZ_UUID}
""")
    os.chmod("config.yml", 0o600)
    return True


def start_agent():
    if not ARGO_DOMAIN or not agent_config():
        return None
    lib = load_lib(f"v1-{ARCH}.so")
    fn = lib.StartNezhaAgent
    fn.argtypes = [ctypes.c_char_p]
    fn.restype = ctypes.c_int
    payload = json.dumps({"config": os.path.join(ROOT, "config.yml")})

    def run():
        code = fn(payload.encode())
        log(f"agent exited (code {code}), exiting process for restart")
        os._exit(1)

    threading.Thread(target=run, daemon=True, name="agent").start()
    log("agent started")
    return lib


def backup_thread():
    """Daily backup, built in so it cannot be forgotten: after 04:00
    Asia/Shanghai, once per day, run backup.sh if the backup
    Environment variables are set. Marker file prevents repeats
    across restarts."""
    if not os.environ.get("ZIP_PASSWORD"):
        log("daily backup: ZIP_PASSWORD not set in Environment, "
            "backup will NOT run")
        return
    if not os.path.exists("backup_key"):
        log("daily backup: backup_key missing, backup will NOT run")
        return
    tz = datetime.timezone(datetime.timedelta(hours=8))
    while True:
        now = datetime.datetime.now(tz)
        today = now.strftime("%Y-%m-%d")
        marker = os.path.join("logs", ".last-backup")
        done = ""
        try:
            done = open(marker, encoding="utf-8").read().strip()
        except OSError:
            pass
        if now.hour >= 4 and done != today:
            log("daily backup: running backup.sh")
            rc = -1
            try:
                with open(os.path.join("logs", "backup.log"), "ab") as lf:
                    rc = subprocess.run(["bash", "backup.sh"], stdout=lf,
                                        stderr=subprocess.STDOUT,
                                        timeout=1800).returncode
                log(f"daily backup: backup.sh exit {rc}")
            except Exception as e:
                log(f"daily backup: failed to run backup.sh: {e}")
            if rc == 0:
                # Marker only on success: a failed day (e.g. missing
                # BACKUP_REPO) must retry, not be burned for the day.
                try:
                    with open(marker, "w", encoding="utf-8") as f:
                        f.write(today)
                except OSError:
                    pass
            else:
                log("daily backup: will retry in 1 hour")
                time.sleep(3600)
        time.sleep(60)


def main():
    ensure_config()
    keep = [start_dashboard(), start_cloudflared()]
    # agent needs the dashboard up first (secret + registration target)
    keep.append(start_agent())
    # All .so files are loaded and deleted; drop the empty cache dir.
    if CACHE:
        try:
            os.rmdir(CACHE)
        except OSError:
            pass
    log("all components started, keeping alive")
    threading.Thread(target=backup_thread, daemon=True,
                     name="daily-backup").start()
    # Platform restart sends SIGTERM; the Go libraries' own graceful
    # shutdown can leave this process half-dead (tunnel unregistered,
    # HTTP still serving, no new process started). Exit outright so
    # the platform starts a fresh process with all components.
    def _term(signum, frame):
        log(f"signal {signum} received, exiting for restart")
        os._exit(0)
    signal.signal(signal.SIGTERM, _term)
    signal.signal(signal.SIGINT, _term)
    fails = 0
    while True:
        time.sleep(30)
        try:
            with urllib.request.urlopen(
                    f"http://127.0.0.1:{PORT}/", timeout=10) as r:
                ok = r.status == 200
        except Exception:
            ok = False
        fails = 0 if ok else fails + 1
        if fails >= 4:
            log("dashboard health check failed 4 times, exiting for restart")
            os._exit(1)


if __name__ == "__main__":
    main()
